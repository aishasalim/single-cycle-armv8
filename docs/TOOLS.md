# Tooling — `tools/assemble.py`

The single supporting Python tool in this project is `tools/assemble.py`:
a tiny, dependency-free assembler that converts a readable assembly
source file into the two hex files the SystemVerilog testbench expects
to see.

Why it exists:

* Hand-encoding instructions is how Bug #6 happened (a swapped nibble
  in `STUR XZR, [XZR, #0x10]`). The assembler is the structural fix:
  *one source of truth* for what each test does.
* Writing new tests now takes a few minutes instead of an hour.
* It self-tests against known encodings (`--self-test`) and against the
  existing checked-in hex files (`--roundtrip`), so a drift in the
  encoder shows up immediately, not in a future debug session.

```text
  .s source       ┌────────────────────┐    .imem.hex   ┌─────────────────┐
  (human)         │  tools/assemble.py │   ────────────►│  $readmemh in   │
                  │                    │    .dmem.hex   │  SingleCycleProc│
                  │  pass 1: labels    │   ────────────►│      _tb.sv     │
                  │  pass 2: encode    │                └─────────────────┘
                  └────────────────────┘
```

---

## Quick start

```bash
# Assemble one source file → .imem.hex + .dmem.hex next to it
python3 tools/assemble.py tb/tests/arith.s

# Optional listing (PC : opcode : source — useful in waveform debug)
python3 tools/assemble.py tb/tests/arith.s --listing

# Run the encoder against a built-in table of known-good encodings
python3 tools/assemble.py --self-test

# Re-assemble every .s in tb/tests and confirm machine code matches
# what is currently checked in.
python3 tools/assemble.py --roundtrip tb/tests/*.s
```

Or via the Makefile:

```bash
make asm            # build every tb/tests/*.s -> .imem.hex
make asm-selftest   # encoder regression (30/30 known instructions)
make asm-roundtrip  # check assembler output vs. checked-in hex
```

The regression flow stays identical:

```bash
make asm regress    # rebuild hex from source, then run full SV regression
```

---

## Source-file syntax

A source file (`.s`) has two optional sections.

### `.text` — instructions

```asm
.text 0                         ; optional start address (default 0)

start:                          ; labels — bare or in front of an instruction
        LDUR    X1, [XZR, #0]
loop:   ADDI    X1, X1, #1
        CBZ     X1, end         ; assembler resolves the displacement
        B       loop
end:    B       .               ; halt sentinel (B to self -> 0x14000000)
```

Comment markers: `//` and `;` both run to end of line.

### `.data` — initial memory contents

```asm
.data 0
        .org    0x00
        .quad   0xDEADBEEFCAFEBABE     ; 8 big-endian bytes
        .org    0x10
        .byte   0xAA, 0xBB, 0xCC, 0xDD ; one byte each
```

* `.org <addr>` resets the current address inside the active section.
* `.quad` / `.word` / `.byte` emit 8 / 4 / 1 bytes respectively, in
  big-endian order to match `rtl/DataMemory.v`'s layout.
* Anything in `.data` becomes the `<name>.dmem.hex` file; the
  testbench loads it via `$readmemh` at time 0.

### Supported instructions

| Family            | Mnemonic                           | Operand form                        |
|-------------------|------------------------------------|-------------------------------------|
| R-type ALU        | `ADD SUB AND ORR EOR`              | `Rd, Rn, Rm`                        |
| R-type shifts     | `LSLV LSRV`                        | `Rd, Rn, Rm`                        |
| I-type ALU        | `ADDI SUBI`                        | `Rd, Rn, #imm12`                    |
| Memory            | `LDUR STUR`                        | `Rt, [Rn{, #imm9}]`                 |
| Branches          | `B`                                | `<label>` &#124; `#imm26` &#124; `.` |
|                   | `CBZ`                              | `Rt, <label>` &#124; `Rt, #imm19`   |
| Move-wide         | `MOVZ`                             | `Rd, #imm16{, LSL #hw}` (hw ∈ {0,16,32,48}) |
| HINT              | `NOP`                              | —                                   |
| Alias             | `CMP`                              | `Rn, Rm`  (= `SUBS XZR, Rn, Rm`)    |

`XZR` and `X31` mean the same register. Numeric literals accept
decimal, `0x...`, `0b...`, and a leading `-` for signed immediates.

---

## Worked examples

### Example 1 — `arith.s`

`tb/tests/arith.s` (excerpt):

```asm
.text 0
        LDUR    X1,  [XZR, #0]          ; X1 = 0xF0F0F0F0F0F0F0F0
        LDUR    X2,  [XZR, #8]          ; X2 = 0x0F0F0F0F0F0F0F0F
        ADD     X4,  X1,  X2            ; X4 = 0xFFFFFFFFFFFFFFFF
        SUB     X5,  X1,  X2            ; X5 = 0xE1E1E1E1E1E1E1E1
        LSLV    X11, X1,  X3            ; X11 = X1 << 4
        B       .
```

Generated `tb/tests/arith.imem.hex` (excerpt):

```hex
@0
F84003E1   // 0x00: LDUR    X1,  [XZR, #0]
F84083E2   // 0x04: LDUR    X2,  [XZR, #8]
8B020024   // 0x0C: ADD     X4,  X1,  X2
CB020025   // 0x10: SUB     X5,  X1,  X2
9AC3202B   // 0x20: LSLV    X11, X1,  X3
14000000   // 0x30: B       .
```

The comments on the right-hand side are the original source lines —
exactly what you want next to an opcode when debugging a waveform.

### Example 2 — building a 64-bit constant with `MOVZ`

`tb/tests/immediate.s` (excerpt):

```asm
        MOVZ    X1, #0x1234                 ; low 16 bits
        MOVZ    X2, #0x5678, LSL #16
        MOVZ    X3, #0xABCD, LSL #32
        MOVZ    X4, #0xFFFF, LSL #48        ; top 16 bits
        ORR     X9, X7, X8                  ; X9 = 0xFFFF_ABCD_5678_1234
        B       .
```

After `python3 tools/assemble.py tb/tests/immediate.s --listing`:

```
  PC      OPCODE    source
  0x0000  D2824681  MOVZ    X1, #0x1234
  0x0004  D2AACF02  MOVZ    X2, #0x5678, LSL #16
  0x0008  D2D579A3  MOVZ    X3, #0xABCD, LSL #32
  0x000C  D2FFFFE4  MOVZ    X4, #0xFFFF, LSL #48
  …
  0x0024  14000000  B       .
```

### Example 3 — labels and signed branches

`tb/tests/branch.s` (sketch):

```asm
.text 0
        ADDI    X1, XZR, #3              ; counter
        ADDI    X2, XZR, #0
loop:   CBZ     X1, done                 ; forward branch via label
        ADDI    X2, X2, #1
        SUBI    X1, X1, #1
        B       loop                     ; backward branch via label
done:   STUR    X2, [XZR, #0x18]
        B       .
```

The assembler does all the `(label_addr − pc) / 4` arithmetic; if a
label is missing or the displacement overflows the 19-bit / 26-bit
field, you get a precise line number error.

---

## How to add a new test

```bash
# 1. Write the source
$EDITOR tb/tests/foo.s

# 2. Assemble
python3 tools/assemble.py tb/tests/foo.s        # → foo.imem.hex (+ foo.dmem.hex)

# 3. Add a scoreboard for it in tb/SingleCycleProc_tb.sv
#    (look at scoreboard_arith / scoreboard_edge_chain for templates).

# 4. Add the test name to tools/run_regression.sh's discovery filter
#    (or just keep the default — every <name>.imem.hex is picked up).

# 5. Run
make asm regress
```

If you only want to sanity-check the encoder before wiring up a
scoreboard, run `python3 tools/assemble.py tb/tests/foo.s --listing`
and inspect `tb/tests/foo.lst` — it shows the exact byte the testbench
will see at each PC.

---

## Self-tests

The assembler ships with two layers of its own verification:

1. **Encoder regression (`--self-test`).** 30 hand-written
   `(asm, expected_hex)` pairs, one per instruction family, including
   awkward cases (`LDUR` with `#-256`, `MOVZ … LSL #48`, the halt
   sentinel `B .`, `CMP` aliasing onto `SUBS XZR`). Any change to the
   encoder that breaks a known encoding fails here loudly.

2. **Round-trip (`--roundtrip tb/tests/*.s`).** Re-assemble every
   source file and confirm the resulting machine code matches the
   `.imem.hex` already in the repo, token-for-token. This catches
   silent divergence between "what the source says" and "what the CPU
   has been simulated against."

Both are wired into the Makefile (`make asm-selftest`,
`make asm-roundtrip`) and complete in well under a second.

---

## Limitations & deliberate non-features

* No macros, no `.equ`, no `.include`. Test programs are small enough
  that a flat listing is more debuggable than a layer of abstraction.
* No ELF / Mach-O / a.out — just plain `$readmemh` text. That's the
  format the testbench already understands.
* No LSL/LSR *immediate* form (those need `UBFM`, which isn't
  implemented in the RTL yet — see `docs/ARCHITECTURE.md` future work).
  Use `LSLV` / `LSRV` with a register holding the shift amount.
* No `BL` / `RET` / stack — the CPU is single-cycle and stateless;
  there's no link register or stack pointer to model.
