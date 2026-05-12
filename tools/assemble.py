#!/usr/bin/env python3
"""
assemble.py - Minimal ARMv8-style assembler for the single-cycle CPU.

Takes one .s source file with `.text` (code) and optional `.data`
(memory init) sections and emits the two hex files the SystemVerilog
testbench expects:

    <stem>.imem.hex     instruction memory (one 32-bit word per line)
    <stem>.dmem.hex     data memory initial contents (byte-granular)

Output is byte-equivalent to the existing hand-written hex files; the
round-trip is checked by `make asm-roundtrip` and by --self-test.

Usage:
    python tools/assemble.py SOURCE.s            # → SOURCE.imem.hex etc.
    python tools/assemble.py SOURCE.s -o OUT.imem.hex
    python tools/assemble.py SOURCE.s --listing  # also write SOURCE.lst
    python tools/assemble.py --self-test         # validate the encoder

Supported subset (matches docs/ARCHITECTURE.md):

    R-type ALU      ADD,  SUB,  AND,  ORR,  EOR     Rd, Rn, Rm
    R-type shift    LSLV, LSRV                      Rd, Rn, Rm
    I-type ALU      ADDI, SUBI                      Rd, Rn, #imm12
    Memory          LDUR, STUR                      Rt, [Rn{, #imm9}]
    Branches        B                               <label> | #imm26 | .
                    CBZ                             Rt, <label> | #imm19
    Move-wide       MOVZ                            Rd, #imm16{, LSL #hw}
    HINT            NOP                             (encodes 0xD503201F)
    Alias           CMP                             Rn, Rm
                       (= SUBS XZR, Rn, Rm, opcode 0xEB000000)

    Halt sentinel:   B .   (`B` to the same address; encodes 0x14000000)
                     The testbench detects this as end-of-program.

Source directives:

    .text [<addr>]      mark code section, optional start address (default 0)
    .data [<addr>]      mark data section, optional start address (default 0)
    .org <addr>         set current address within the current section
    .quad <val>         emit 8 bytes (big-endian, matches DataMemory layout)
    .word <val>         emit 4 bytes (big-endian)
    .byte <v>[,<v>...]  emit one or more bytes
    <label>:            declare a branch target at the current address;
                        may stand alone or precede an instruction

Comments are `//` or `;` to end of line. Numeric literals accept
decimal, `0x...`, `0b...`, and a leading `-` for signed immediates.
Register names are `X0..X31` or `XZR` (case-insensitive).
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path


# =====================================================================
#  Bit-level encoders
# =====================================================================

ALU_RTYPE_OP11 = {
    'ADD': 0b10001011000,
    'SUB': 0b11001011000,
    'AND': 0b10001010000,
    'ORR': 0b10101010000,
    'EOR': 0b11001010000,
}

DP2_OP6 = {  # data-processing 2-source — bits[15:10]
    'LSLV': 0b001000,
    'LSRV': 0b001001,
}
DP2_BASE_OP11 = 0b10011010110  # bits[31:21] for LSLV/LSRV

IIMM_OP10 = {
    'ADDI': 0b1001000100,
    'SUBI': 0b1101000100,
}

MEM_OP11 = {
    'LDUR': 0b11111000010,
    'STUR': 0b11111000000,
}

B_OP6   = 0b000101
CBZ_OP8 = 0b10110100
MOVZ_OP9 = 0b110100101  # sf=1, opc=10, fixed pattern

# CMP Xn, Xm  ≡  SUBS XZR, Xn, Xm  (R-type with opc=11 in bits[30:29])
SUBS_REG_BASE = 0b11101011000 << 21    # 0xEB000000
NOP_ENCODING  = 0xD503201F
HALT_ENCODING = 0x14000000


def enc_rtype_alu(op11: int, rm: int, rn: int, rd: int) -> int:
    return (op11 << 21) | (rm << 16) | (rn << 5) | rd


def enc_dp2(rm: int, op6: int, rn: int, rd: int) -> int:
    return (DP2_BASE_OP11 << 21) | (rm << 16) | (op6 << 10) | (rn << 5) | rd


def enc_iimm(op10: int, imm12: int, rn: int, rd: int) -> int:
    return (op10 << 22) | ((imm12 & 0xFFF) << 10) | (rn << 5) | rd


def enc_mem(op11: int, imm9: int, rn: int, rt: int) -> int:
    return (op11 << 21) | ((imm9 & 0x1FF) << 12) | (rn << 5) | rt


def enc_b(imm26: int) -> int:
    return (B_OP6 << 26) | (imm26 & 0x3FFFFFF)


def enc_cbz(imm19: int, rt: int) -> int:
    return (CBZ_OP8 << 24) | ((imm19 & 0x7FFFF) << 5) | rt


def enc_movz(hw: int, imm16: int, rd: int) -> int:
    return (MOVZ_OP9 << 23) | ((hw & 0x3) << 21) | ((imm16 & 0xFFFF) << 5) | rd


def enc_cmp(rn: int, rm: int) -> int:
    return SUBS_REG_BASE | (rm << 16) | (rn << 5) | 31


# =====================================================================
#  Lexer / parser helpers
# =====================================================================

class AsmError(Exception):
    pass


def err(line_no: int, msg: str, line: str | None = None) -> None:
    snippet = f"   {line.rstrip()!r}" if line is not None else ""
    raise AsmError(f"line {line_no}: {msg}{snippet}")


# Strip `//` or `;` comments while respecting string-free input.
_COMMENT_RE = re.compile(r'(//|;).*$')

def strip_comment(line: str) -> str:
    return _COMMENT_RE.sub('', line)


_REG_RE = re.compile(r'^[Xx](\d{1,2})$')

def parse_reg(tok: str, line_no: int) -> int:
    t = tok.strip().rstrip(',')
    if t.upper() == 'XZR':
        return 31
    m = _REG_RE.match(t)
    if not m:
        err(line_no, f"expected register, got '{tok}'")
    n = int(m.group(1))
    if not 0 <= n <= 31:
        err(line_no, f"register index X{n} out of range [0, 31]")
    return n


def parse_int(tok: str, line_no: int) -> int:
    """Parse a hex/binary/decimal integer literal, possibly with a leading '-' or '#'."""
    s = tok.strip().rstrip(',')
    if s.startswith('#'):
        s = s[1:]
    s = s.strip()
    try:
        if s.startswith('-'):
            return -parse_int(s[1:], line_no)
        if s.lower().startswith('0x'):
            return int(s, 16)
        if s.lower().startswith('0b'):
            return int(s, 2)
        return int(s, 10)
    except ValueError:
        err(line_no, f"could not parse integer literal '{tok}'")


def to_unsigned(v: int, bits: int, line_no: int, label: str = "immediate") -> int:
    lo = -(1 << (bits - 1))
    hi = (1 << bits) - 1
    if not lo <= v <= hi:
        err(line_no, f"{label} {v} out of {bits}-bit range")
    return v & ((1 << bits) - 1)


def split_operands(s: str) -> list[str]:
    """Split a comma-separated operand list while keeping [...] groups intact."""
    parts: list[str] = []
    buf = ''
    depth = 0
    for c in s:
        if c == '[':
            depth += 1
            buf += c
        elif c == ']':
            depth -= 1
            buf += c
        elif c == ',' and depth == 0:
            parts.append(buf.strip())
            buf = ''
        else:
            buf += c
    if buf.strip():
        parts.append(buf.strip())
    return parts


def parse_mem_operand(tok: str, line_no: int) -> tuple[int, int]:
    """Parse `[Xn]` or `[Xn, #imm9]`. Returns (Rn, imm9_int)."""
    t = tok.strip()
    if not (t.startswith('[') and t.endswith(']')):
        err(line_no, f"expected memory operand [Xn{{, #imm9}}], got '{tok}'")
    inner = t[1:-1].strip()
    pieces = split_operands(inner)
    if len(pieces) == 1:
        return parse_reg(pieces[0], line_no), 0
    if len(pieces) == 2:
        rn = parse_reg(pieces[0], line_no)
        imm = parse_int(pieces[1], line_no)
        return rn, imm
    err(line_no, f"memory operand has too many parts: '{tok}'")


# =====================================================================
#  Assembler core
# =====================================================================

@dataclass
class CodeInstr:
    addr: int          # byte address in IMEM
    raw: str           # original source line (for listing)
    line_no: int
    operands: list[str]
    mnemonic: str


@dataclass
class DataByte:
    addr: int
    value: int


@dataclass
class Program:
    code: list[CodeInstr] = field(default_factory=list)
    data: list[DataByte] = field(default_factory=list)
    labels: dict[str, int] = field(default_factory=dict)   # name → byte address (text only)


# ---------- Pass 1: collect labels, split sections ------------------

def pass1(source: str) -> Program:
    prog = Program()
    section = 'text'
    text_addr = 0
    data_addr = 0

    for line_no, raw_line in enumerate(source.splitlines(), start=1):
        stripped = strip_comment(raw_line).strip()
        if not stripped:
            continue

        # Section directive: `.text [addr]` or `.data [addr]`.
        if stripped.startswith('.text') or stripped.startswith('.data'):
            tokens = stripped.split()
            section = tokens[0][1:]   # 'text' or 'data'
            if len(tokens) > 1:
                addr = parse_int(tokens[1], line_no)
                if section == 'text':
                    text_addr = addr
                else:
                    data_addr = addr
            continue

        # .org sets current address within the active section.
        if stripped.startswith('.org'):
            parts = stripped.split()
            if len(parts) != 2:
                err(line_no, ".org requires exactly one argument", raw_line)
            addr = parse_int(parts[1], line_no)
            if section == 'text':
                text_addr = addr
            else:
                data_addr = addr
            continue

        # Data directives — only in .data
        if stripped.startswith('.quad') or stripped.startswith('.word') \
                or stripped.startswith('.byte'):
            if section != 'data':
                err(line_no, f"'{stripped.split()[0]}' only allowed inside .data section",
                    raw_line)
            data_addr = _emit_data(stripped, data_addr, prog.data, line_no, raw_line)
            continue

        # Label declaration (possibly followed by an instruction on the same line)
        if ':' in stripped and not stripped.startswith('.'):
            name, _, rest = stripped.partition(':')
            name = name.strip()
            if not name.isidentifier():
                err(line_no, f"invalid label name '{name}'", raw_line)
            if name in prog.labels:
                err(line_no, f"label '{name}' already defined", raw_line)
            if section != 'text':
                err(line_no, "labels are only meaningful in .text", raw_line)
            prog.labels[name] = text_addr
            stripped = rest.strip()
            if not stripped:
                continue

        # Instruction
        if section != 'text':
            err(line_no, f"instruction outside .text: '{stripped}'", raw_line)
        mnemonic, _, rest = stripped.partition(' ')
        mnemonic = mnemonic.upper()
        operands = split_operands(rest)
        prog.code.append(CodeInstr(
            addr=text_addr, raw=raw_line, line_no=line_no,
            mnemonic=mnemonic, operands=operands,
        ))
        text_addr += 4

    return prog


def _emit_data(stripped: str, addr: int, out: list[DataByte],
               line_no: int, raw_line: str) -> int:
    directive, _, rest = stripped.partition(' ')
    values = split_operands(rest)
    if not values:
        err(line_no, f"{directive} needs at least one value", raw_line)

    width_bytes = {'.quad': 8, '.word': 4, '.byte': 1}[directive]
    for v_tok in values:
        v = parse_int(v_tok, line_no)
        if v < 0:
            v = (1 << (width_bytes * 8)) + v   # signed → 2's complement
        if v >> (width_bytes * 8) != 0:
            err(line_no, f"value {v_tok} doesn't fit in {width_bytes} bytes", raw_line)
        for i in range(width_bytes):
            byte = (v >> ((width_bytes - 1 - i) * 8)) & 0xFF   # big-endian
            out.append(DataByte(addr=addr + i, value=byte))
        addr += width_bytes
    return addr


# ---------- Pass 2: encode instructions, resolve labels --------------

def resolve_branch_imm(tok: str, pc: int, prog: Program, line_no: int,
                       width: int) -> int:
    """Return the signed branch immediate in *instruction units*.

    Accepted operand forms:
        .                  -- the current PC (encodes to 0 → halt sentinel)
        <label>            -- name of a `.text` label; assembler computes
                              (label_addr - pc) / 4 automatically.
        #<N>               -- literal instruction count, signed. So
                              `B #-3` jumps back three instructions.
    """
    if tok == '.':
        return 0

    if tok in prog.labels:
        delta_bytes = prog.labels[tok] - pc
        if delta_bytes % 4 != 0:
            err(line_no, f"branch target '{tok}' is not 4-byte aligned")
        imm = delta_bytes // 4

    elif tok.startswith('#') or tok.lstrip('-').isdigit() \
            or tok.lower().lstrip('-').startswith(('0x', '0b')):
        # `#N` (or bare N) is an instruction-count literal.
        imm = parse_int(tok, line_no)

    else:
        err(line_no, f"unknown branch target '{tok}' (no such label)")

    lo = -(1 << (width - 1))
    hi = (1 << (width - 1)) - 1
    if not lo <= imm <= hi:
        err(line_no,
            f"branch displacement {imm} (instr) out of {width}-bit signed range")
    return imm & ((1 << width) - 1)


def encode(prog: Program) -> list[tuple[int, int, str, int]]:
    """Encode every instruction. Returns list of (addr, word, raw_line, line_no)."""
    out = []
    for ins in prog.code:
        m = ins.mnemonic
        ops = ins.operands

        if m in ALU_RTYPE_OP11:
            _expect_args(m, ops, 3, ins)
            rd, rn, rm = (parse_reg(o, ins.line_no) for o in ops)
            word = enc_rtype_alu(ALU_RTYPE_OP11[m], rm, rn, rd)

        elif m in DP2_OP6:
            _expect_args(m, ops, 3, ins)
            rd, rn, rm = (parse_reg(o, ins.line_no) for o in ops)
            word = enc_dp2(rm, DP2_OP6[m], rn, rd)

        elif m in IIMM_OP10:
            _expect_args(m, ops, 3, ins)
            rd = parse_reg(ops[0], ins.line_no)
            rn = parse_reg(ops[1], ins.line_no)
            imm12 = to_unsigned(parse_int(ops[2], ins.line_no), 12, ins.line_no,
                                f"{m} imm12")
            word = enc_iimm(IIMM_OP10[m], imm12, rn, rd)

        elif m in MEM_OP11:
            _expect_args(m, ops, 2, ins)
            rt = parse_reg(ops[0], ins.line_no)
            rn, imm = parse_mem_operand(ops[1], ins.line_no)
            imm9 = to_unsigned(imm, 9, ins.line_no, f"{m} imm9")
            word = enc_mem(MEM_OP11[m], imm9, rn, rt)

        elif m == 'B':
            _expect_args(m, ops, 1, ins)
            imm26 = resolve_branch_imm(ops[0], ins.addr, prog, ins.line_no, 26)
            word = enc_b(imm26)

        elif m == 'CBZ':
            _expect_args(m, ops, 2, ins)
            rt = parse_reg(ops[0], ins.line_no)
            imm19 = resolve_branch_imm(ops[1], ins.addr, prog, ins.line_no, 19)
            word = enc_cbz(imm19, rt)

        elif m == 'MOVZ':
            if len(ops) not in (2, 3):
                err(ins.line_no, f"MOVZ expects 2 or 3 operands, got {len(ops)}", ins.raw)
            rd = parse_reg(ops[0], ins.line_no)
            imm16 = to_unsigned(parse_int(ops[1], ins.line_no), 16, ins.line_no,
                                "MOVZ imm16")
            hw = 0
            if len(ops) == 3:
                # Expect "LSL #N" with N in {0, 16, 32, 48}.
                lsl_tok = ops[2].strip()
                m_lsl = re.match(r'^LSL\s+#?(-?\w+)$', lsl_tok, re.IGNORECASE)
                if not m_lsl:
                    err(ins.line_no, f"MOVZ shift must be 'LSL #N', got '{lsl_tok}'",
                        ins.raw)
                shift = parse_int(m_lsl.group(1), ins.line_no)
                if shift not in (0, 16, 32, 48):
                    err(ins.line_no, f"MOVZ shift must be 0/16/32/48, got {shift}",
                        ins.raw)
                hw = shift // 16
            word = enc_movz(hw, imm16, rd)

        elif m == 'CMP':
            _expect_args(m, ops, 2, ins)
            rn = parse_reg(ops[0], ins.line_no)
            rm = parse_reg(ops[1], ins.line_no)
            word = enc_cmp(rn, rm)

        elif m == 'NOP':
            _expect_args(m, ops, 0, ins)
            word = NOP_ENCODING

        else:
            err(ins.line_no, f"unknown mnemonic '{m}'", ins.raw)

        out.append((ins.addr, word, ins.raw, ins.line_no))
    return out


def _expect_args(mnemonic: str, ops: list[str], n: int, ins: CodeInstr) -> None:
    if len(ops) != n:
        err(ins.line_no,
            f"{mnemonic} expects {n} operand(s), got {len(ops)}",
            ins.raw)


# =====================================================================
#  Output writers
# =====================================================================

def write_imem_hex(path: Path, encoded: list[tuple[int, int, str, int]],
                   source_name: str) -> None:
    """Write a .imem.hex compatible with $readmemh + @0 directive."""
    if not encoded:
        path.write_text("@0\n14000000   // empty program: B .\n")
        return
    encoded_sorted = sorted(encoded, key=lambda e: e[0])
    # Ensure contiguous from base address; pad gaps with NOP_HALT (B .).
    base = encoded_sorted[0][0]
    last = base
    lines = [
        f"// =====================================================================",
        f"//  {path.name}  --  generated by tools/assemble.py from {source_name}",
        f"//  Do not edit by hand; rerun `make asm` (or `python tools/assemble.py`).",
        f"// =====================================================================",
        f"@{base:X}",
    ]
    for addr, word, raw, _ in encoded_sorted:
        while last < addr:
            lines.append(f"14000000   // 0x{last:02X}: (pad: B .)")
            last += 4
        comment = strip_comment(raw).strip()
        lines.append(f"{word:08X}   // 0x{addr:02X}: {comment}")
        last = addr + 4
    path.write_text("\n".join(lines) + "\n")


def write_dmem_hex(path: Path, data: list[DataByte], source_name: str) -> None:
    """Write a .dmem.hex with @<addr> directives for non-contiguous spans."""
    if not data:
        path.write_text(
            "// no .data section in source — file exists so $readmemh has a target\n"
            "@00\n00 00 00 00 00 00 00 00\n"
        )
        return
    data_sorted = sorted(data, key=lambda b: b.addr)
    lines = [
        f"// =====================================================================",
        f"//  {path.name}  --  generated by tools/assemble.py from {source_name}",
        f"// =====================================================================",
    ]
    prev_addr = None
    cur_row: list[str] = []
    cur_addr = None
    for db in data_sorted:
        if prev_addr is None or db.addr != prev_addr + 1:
            if cur_row:
                lines.append(" ".join(cur_row))
                cur_row = []
            lines.append(f"@{db.addr:X}")
            cur_addr = db.addr
        cur_row.append(f"{db.value:02X}")
        prev_addr = db.addr
    if cur_row:
        lines.append(" ".join(cur_row))
    path.write_text("\n".join(lines) + "\n")


def write_listing(path: Path, encoded: list[tuple[int, int, str, int]],
                  source_name: str) -> None:
    """Pretty-print PC : machine code : source — handy for debugging."""
    lines = [
        f"; listing for {source_name}",
        f"; {'PC':>6}  {'OPCODE':>8}  source",
        f"; {'-'*6}  {'-'*8}  {'-'*40}",
    ]
    for addr, word, raw, _ in sorted(encoded, key=lambda e: e[0]):
        src = strip_comment(raw).strip() or raw.strip()
        lines.append(f"  0x{addr:04X}  {word:08X}  {src}")
    path.write_text("\n".join(lines) + "\n")


# =====================================================================
#  Self-test  (run with `python tools/assemble.py --self-test`)
# =====================================================================

# Each tuple is (assembly snippet, expected 32-bit hex). The snippets
# were lifted from tb/tests/*.imem.hex during Week 5 development, so
# any drift in the encoder shows up as a mismatch here long before the
# regression catches it.
SELF_TEST_CASES = [
    # R-type ALU
    ("ADD  X4, X1, X2",                0x8B020024),   # arith
    ("SUB  X5, X1, X2",                0xCB020025),
    ("AND  X6, X1, X2",                0x8A020026),
    ("ORR  X7, X1, X2",                0xAA020027),
    ("EOR  X8, X1, X2",                0xCA020028),
    # R-type shift (data-processing 2-source)
    ("LSLV X11, X1, X3",               0x9AC3202B),
    ("LSRV X12, X1, X3",               0x9AC3242C),
    # I-type
    ("ADDI X9, X1, #0x10",             0x91004029),
    ("SUBI X10, X1, #0x01",            0xD100042A),
    ("ADDI X2, XZR, #0x200",           0x910803E2),   # edge_imm base
    ("ADDI X4, XZR, #0x42",            0x91010BE4),   # branch test
    ("SUBI X8, XZR, #0x001",           0xD10007E8),
    # Memory
    ("LDUR X1, [XZR, #0]",             0xF84003E1),
    ("LDUR X2, [XZR, #8]",             0xF84083E2),
    ("LDUR X6, [X5, #-8]",             0xF85F80A6),   # negative imm9
    ("LDUR X4, [X2, #248]",            0xF84F8044),   # +248
    ("LDUR X5, [X2, #-256]",           0xF8500045),   # -256 (min signed imm9)
    ("STUR X1, [XZR, #0x18]",          0xF80183E1),
    ("STUR X31, [XZR, #0x10]",         0xF80103FF),   # XZR store
    # Branches
    ("B .",                            0x14000000),   # halt sentinel
    ("B #2",                           0x14000002),   # forward by 2 instructions
    ("B #-3",                          0x17FFFFFD),   # backward by 3
    ("CBZ X1, #4",                     0xB4000081),
    ("CBZ X3, #2",                     0xB4000043),
    # Move-wide
    ("MOVZ X1, #0x1234",               0xD2824681),
    ("MOVZ X2, #0x5678, LSL #16",      0xD2AACF02),
    ("MOVZ X3, #0xABCD, LSL #32",      0xD2D579A3),
    ("MOVZ X4, #0xFFFF, LSL #48",      0xD2FFFFE4),
    # HINT / alias
    ("NOP",                            0xD503201F),
    ("CMP X1, X2",                     0xEB02003F),
]


def run_roundtrip(sources: list[Path]) -> int:
    """For each source.s, re-assemble and compare to the checked-in .imem.hex.

    Compares only the hex tokens (4-byte words and @addr directives), so
    differences in comments / whitespace / @-directive granularity don't
    register as drift. This is what `make asm-roundtrip` calls.
    """
    failures = 0
    for src in sources:
        orig = src.with_suffix('.imem.hex')
        if not orig.exists():
            print(f"  [SKIP] {src}  (no checked-in {orig.name})")
            continue
        try:
            prog = pass1(src.read_text())
            encoded = encode(prog)
        except AsmError as e:
            print(f"  [FAIL] {src}  -> assembler error: {e}")
            failures += 1
            continue
        # Extract just the machine words from both sides.
        got_words = [w for (_addr, w, _raw, _ln) in sorted(encoded)]
        want_words = []
        for line in orig.read_text().splitlines():
            tok = strip_comment(line).strip()
            if not tok or tok.startswith('@'):
                continue
            try:
                want_words.append(int(tok, 16))
            except ValueError:
                pass
        if got_words == want_words:
            print(f"  [PASS] {src}  -> {len(got_words)} words match {orig.name}")
        else:
            print(f"  [FAIL] {src}  diverged from {orig.name}")
            for i, (g, w) in enumerate(zip(got_words, want_words)):
                if g != w:
                    print(f"           idx {i:>3}: got 0x{g:08X}, want 0x{w:08X}")
                    break
            if len(got_words) != len(want_words):
                print(f"           length: got {len(got_words)}, want {len(want_words)}")
            failures += 1
    print(f"\nround-trip: {len(sources) - failures}/{len(sources)} sources match")
    return 0 if failures == 0 else 1


def run_self_test() -> int:
    failures = 0
    for asm_line, expected in SELF_TEST_CASES:
        src = f".text\n{asm_line}\n"
        try:
            prog = pass1(src)
            encoded = encode(prog)
            got = encoded[0][1] if encoded else None
        except AsmError as e:
            print(f"  [FAIL] {asm_line!r}  -> error: {e}")
            failures += 1
            continue
        if got == expected:
            print(f"  [PASS] {asm_line:<40}  -> 0x{got:08X}")
        else:
            print(f"  [FAIL] {asm_line:<40}  -> got 0x{got:08X}, expected 0x{expected:08X}")
            failures += 1
    total = len(SELF_TEST_CASES)
    print(f"\nself-test: {total - failures}/{total} encodings match")
    return 0 if failures == 0 else 1


# =====================================================================
#  CLI
# =====================================================================

def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument("source", nargs="?", type=Path,
                    help="assembly source file (.s)")
    ap.add_argument("-o", "--imem-out", type=Path, default=None,
                    help="output .imem.hex path (default: derived from source)")
    ap.add_argument("-d", "--dmem-out", type=Path, default=None,
                    help="output .dmem.hex path (default: derived from source)")
    ap.add_argument("-l", "--listing", action="store_true",
                    help="also write a .lst file with PC / opcode / source")
    ap.add_argument("--self-test", action="store_true",
                    help="run the encoder regression and exit")
    ap.add_argument("--roundtrip", nargs='+', type=Path, default=None,
                    metavar="SRC.s",
                    help="re-assemble each SRC.s and compare to its checked-in .imem.hex")
    args = ap.parse_args(argv)

    if args.self_test:
        return run_self_test()

    if args.roundtrip:
        return run_roundtrip(args.roundtrip)

    if args.source is None:
        ap.error("source file required (or pass --self-test / --roundtrip)")

    try:
        src = args.source.read_text()
    except FileNotFoundError:
        print(f"assemble.py: cannot open {args.source}", file=sys.stderr)
        return 2

    try:
        prog = pass1(src)
        encoded = encode(prog)
    except AsmError as e:
        print(f"assemble.py: {args.source}: {e}", file=sys.stderr)
        return 1

    stem = args.source.with_suffix('')
    imem_path = args.imem_out or stem.with_suffix('.imem.hex')
    dmem_path = args.dmem_out or stem.with_suffix('.dmem.hex')

    write_imem_hex(imem_path, encoded, args.source.name)
    write_dmem_hex(dmem_path, prog.data, args.source.name)
    print(f"[asm]   {args.source} -> {imem_path}  ({len(encoded)} instr)")
    if prog.data:
        print(f"[asm]   {args.source} -> {dmem_path}  ({len(prog.data)} bytes)")

    if args.listing:
        lst_path = stem.with_suffix('.lst')
        write_listing(lst_path, encoded, args.source.name)
        print(f"[asm]   {args.source} -> {lst_path}  (listing)")

    return 0


if __name__ == "__main__":
    sys.exit(main())
