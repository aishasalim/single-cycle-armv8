# Architecture

> Single-cycle ARMv8-style 64-bit processor in Verilog-2001 with a
> SystemVerilog self-checking testbench. This document captures the
> module hierarchy, control table, sign-extension details, and
> verification flow. For a high-level intro see
> [`../README.md`](../README.md).

## Module hierarchy

```
SingleCycleProc_tb (tb/SingleCycleProc_tb.sv)
└── singlecycle  (rtl/SingleCycleProc.v)             ← DUT top
    ├── imem    : InstructionMemory  (rtl/InstructionMemory.v)
    ├── ctrl    : control            (rtl/SingleCycleControl.v)
    ├── alu     : ALU                (rtl/ALU.v)
    ├── se      : SignExtender       (rtl/SignExtender.v)
    ├── pclogic : NextPClogic        (rtl/NextPClogic.v)
    ├── rf      : RegisterFile       (rtl/RegisterFile.v)
    └── dmem    : DataMemory         (rtl/DataMemory.v)
```

Mux logic (`ALUSrc`, `MemtoReg`, `Reg2loc`) is inlined in
`SingleCycleProc.v` as `assign` statements.

### Parameterisation summary

| Module               | Parameter            | Default | Purpose                                |
| -------------------- | -------------------- | ------- | -------------------------------------- |
| `singlecycle`        | `RESET_PC`           | `64'h0` | Documentation default for reset vector |
| `singlecycle`        | `IMEM_DEPTH_WORDS`   | 1024    | Forwarded to `InstructionMemory`       |
| `singlecycle`        | `DMEM_DEPTH_BYTES`   | 1024    | Forwarded to `DataMemory`              |
| `InstructionMemory`  | `MEM_DEPTH_WORDS`    | 1024    | Number of 32-bit instruction slots     |
| `DataMemory`         | `MEM_DEPTH_BYTES`    | 1024    | Byte-array size                        |
| `RegisterFile`       | `NUM_REGS`           | 32      | Architectural register count (XZR is last) |
| `RegisterFile`       | `DATA_W`             | 64      | Register width in bits                 |

`DATA_W` is parameterised inside the regfile but the rest of the
datapath assumes 64-bit operands; full data-width parameterisation is
a future refactor.

## Datapath, one cycle at a glance

```
                                ┌─────────────────┐
                                │  NextPClogic    │◀─ zero
            +4 / +offset────────│                 │◀─ branch / uncond_branch
                                └────────┬────────┘
                                         │ nextpc
                                         ▼
                                ┌─────────────────┐
                ┌──────────────▶│  PC reg (negedge│
                │ resetl=0 →    │  CLK)           │
                │   startpc     │                 │
                │               └────────┬────────┘
                │                        │ currentpc
                │           ┌────────────┴────────────┐
                │           ▼                         ▼
                │   ┌───────────────┐         ┌───────────────┐
                │   │ Instruction   │         │  Sign         │  Ctrl=signop
                │   │ Memory (imem) │         │  Extender (se)│◀─────────────┐
                │   └───────┬───────┘         └───────┬───────┘              │
                │           │ instruction[31:0]       │ extimm[63:0]         │
                │           ▼                         │                      │
                │   ┌───────────────┐                 │                      │
                │   │ Control       │── signals ──────┴── opcode  [10:0]─────┤
                │   │ (ctrl)        │                 ──── op2     [ 5:0]────┘
                │   └──┬─────────┬──┘
                │      │         │ aluop, alusrc, mem2reg,
                │      │         │ regwrite, memread, memwrite,
                │      │         │ branch, uncond_branch, reg2loc
                │      ▼         ▼
                │ ┌──────────────────────────────────────────────┐
                │ │ Register File (rf)        Reg2loc mux: rn    │
                │ │  RA = instr[ 9: 5]        picks instr[4:0]   │
                │ │  RB = mux(rn-field)        or instr[20:16]   │
                │ │  RW = instr[ 4: 0]                           │
                │ │  X31 reads as zero (XZR alias)               │
                │ └──┬─────────┬────────────────────────────────┬┘
                │    │BusA     │BusB                            │
                │    │         ▼                                │
                │    │   ┌──ALUSrc mux──┐                       │
                │    │   │ BusB or extimm│                      │
                │    │   └───────┬───────┘                      │
                │    │           │                              │
                │    ▼           ▼                              │
                │  ┌───────────────────┐                        │
                │  │   ALU (alu)       │── Zero ─────────▶ NextPClogic
                │  │   AND/OR/XOR/ADD/ │                        │
                │  │   SUB/PassB/      │                        │
                │  │   LSL/LSR         │                        │
                │  └─────────┬─────────┘                        │
                │            │ aluout                           │
                │            ▼                                  │
                │   ┌────────────────┐                          │
                │   │ Data Memory    │                          │
                │   │ (dmem)         │◀── WriteData ────────────┘ (BusB)
                │   └────────┬───────┘
                │            │ readData
                │            ▼
                │     ┌─MemtoReg mux──┐
                └─────│ aluout or rdat│── BusW (writeback to rf on negedge)
                      └───────────────┘
```

The control unit takes a second decode bus `op2 = instruction[15:10]`
in addition to the primary `opcode = instruction[31:21]`. `op2` is
only consulted for the data-processing-2-source opcode (LSLV/LSRV);
everything else ignores it.

## Clocking & reset

| Edge   | Stateful action                                                  |
| ------ | ---------------------------------------------------------------- |
| Posedge| Data memory read commits (`LDUR` ReadData)                       |
| Posedge| Data memory write commits (`STUR`)                               |
| Negedge| PC updates (`currentpc <= nextpc` or `startpc`)                  |
| Negedge| Register file write commits (`registers[RW] <= BusW`)            |

Read paths through `imem`, register file (asynchronous), ALU, sign
extender, and mux fabric are combinational, so a full
fetch → decode → execute → mem → writeback cycle settles within one
clock period of `(2 × HalfClockPeriod) = 120 ns`.

`X31` (XZR) reads zero by the register-file read mux. Writes still
land in `registers[31]` because the write port is unfiltered; programs
that rely on XZR immutability are safe because every consumer goes
through the read mux. A bind-time SVA in the planned verification
layer will assert this property.

`resetl` is **active low**. While asserted, `currentpc` is forced to
the `startpc` input on each negedge. `IMEM` and `DMEM` are initialised
to safe defaults so no spurious register or memory writes can fire
during reset:

* `InstructionMemory.mem[*]` defaults to `0x14000000` (`B .`) — a
  B-type branch with `imm26 = 0`, which yields `regwrite = 0`,
  `memwrite = 0`, and a PC update of `+0` (stays put). Side-effect-free.
* `DataMemory.memBank[*]` defaults to `0x00`.
* `RegisterFile.registers[*]` is uninitialised in RTL; the testbench
  zeros it post-load for deterministic regression checks.

The testbench overrides IMEM/DMEM with `$readmemh` after reset is
held for two clock cycles, then releases reset on a negedge.

## Supported instructions

| Mnemonic     | Family          | Encoding pattern (opcode = instr[31:21])      | ALU op  | Sign-ext | Notes |
| ------------ | --------------- | --------------------------------------------- | ------- | -------- | ----- |
| `AND` (reg)  | R logical       | `?0001010???`                                 | `AND`   | `NONE`   |       |
| `ORR` (reg)  | R logical       | `?0101010???`                                 | `OR`    | `NONE`   |       |
| `EOR` (reg)  | R logical       | `?1001010???`                                 | `XOR`   | `NONE`   |  ← new |
| `ADD` (reg)  | R arithmetic    | `?0?01011???`                                 | `ADD`   | `NONE`   |       |
| `SUB` (reg)  | R arithmetic    | `?1?01011???`                                 | `SUB`   | `NONE`   | `?` on bit 29 also matches `SUBS`, the form used by `CMP` |
| `LSLV`       | DP 2-source     | `?0011010110` + `op2 == 6'b001000`            | `LSL`   | `NONE`   |  ← new |
| `LSRV`       | DP 2-source     | `?0011010110` + `op2 == 6'b001001`            | `LSR`   | `NONE`   |  ← new |
| `ADDI`       | I arithmetic    | `?0?10001???`                                 | `ADD`   | `I`      |       |
| `SUBI`       | I arithmetic    | `?1?10001???`                                 | `SUB`   | `I`      |       |
| `LDUR`       | Load (D)        | `??111000010`                                 | `ADD`   | `D`      | imm9 signed byte offset |
| `STUR`       | Store (D)       | `??111000000`                                 | `ADD`   | `D`      | imm9 signed byte offset |
| `CBZ`        | Cond branch     | `?011010????`                                 | `PASSB` | `CB`     | Zero asserts iff Rt == 0 |
| `B`          | Uncond branch   | `?00101?????`                                 | n/a     | `B`      | `imm26 << 2` displacement |
| `MOVZ`       | Move-wide (imm) | `?10100101??` (bits 22:21 = hw shift code)    | `PASSB` | `MOVZ`   | Zero-extend `imm16`, shift left by `hw * 16` ← new |
| `NOP` (HINT) | HINT            | `11010101000` (full 0xD503201F)               | n/a     | `NONE`   |        |
| `CMP`        | Alias of `SUBS` | shares `SUBREG` pattern (bit 29 = 1; Rd = 31) | `SUB`   | `NONE`   | Write to XZR is invisible via the regfile read mux |

`?` denotes a don't-care bit in the `casez` match.

### Why no `LSL` / `LSR` (immediate)?

Real ARMv8 encodes `LSL Xd, Xn, #imm` and `LSR Xd, Xn, #imm` as
aliases of `UBFM` (bitfield extract/move). Implementing UBFM properly
needs a barrel-extract unit and a richer immediate decode. As an
escape hatch in this microarchitecture, an immediate shift can be
written as:

```asm
    MOVZ    X9, #imm         ; (or LDUR a constant from DMEM)
    LSLV    Xd, Xn, X9
```

Adding genuine `LSL/LSR (immediate)` is on the future-work list.

## Control truth table

Every signal is driven to a real `0` / `1` in every casez arm — no
`1'bz` anywhere — so the unit is synthesisable as-is and assertions
can rely on observable values. Cells marked **0\*** are
don't-cares from a correctness POV (the consumer of that signal is
disabled by another control bit in the same row) but are still
driven to `0` so the wave is clean.

| Instr    | reg2loc | alusrc | mem2reg | regwrite | memread | memwrite | branch | uncond | aluop   | signop  |
| -------- | :-----: | :----: | :-----: | :------: | :-----: | :------: | :----: | :----: | :-----: | :-----: |
| AND      |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `AND`   | `NONE`  |
| ORR      |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `OR`    | `NONE`  |
| EOR      |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `XOR`   | `NONE`  |
| ADD      |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `ADD`   | `NONE`  |
| SUB/SUBS |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `SUB`   | `NONE`  |
| LSLV     |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `LSL`   | `NONE`  |
| LSRV     |    0    |   0    |    0    |    1     |    0    |    0     |   0    |   0    | `LSR`   | `NONE`  |
| ADDI     |    0\*  |   1    |    0    |    1     |    0    |    0     |   0    |   0    | `ADD`   | `I`     |
| SUBI     |    0\*  |   1    |    0    |    1     |    0    |    0     |   0    |   0    | `SUB`   | `I`     |
| LDUR     |    0    |   1    |    1    |    1     |    1    |    0     |   0    |   0    | `ADD`   | `D`     |
| STUR     |    1    |   1    |    0\*  |    0     |    0    |    1     |   0    |   0    | `ADD`   | `D`     |
| CBZ      |    1    |   0    |    0\*  |    0     |    0    |    0     |   1    |   0    | `PASSB` | `CB`    |
| B        |    0\*  |   0\*  |    0\*  |    0     |    0    |    0     |   0    |   1    | `AND`\* | `B`     |
| NOP/HINT |    0    |   0    |    0    |    0     |    0    |    0     |   0    |   0    | `AND`\* | `NONE`  |

`AND*` for `B` / `NOP` is the safe-default value of `aluop`: the ALU
runs but its output is gated off by `regwrite = 0` and `memwrite = 0`.

## ALU operation codes

`rtl/ALU.v` and `rtl/SingleCycleControl.v` share these defines:

| Mnemonic    | Code     | Operation              |
| ----------- | -------- | ---------------------- |
| `ALU_AND`   | `4'b0000`| `BusA & BusB`          |
| `ALU_OR`    | `4'b0001`| `BusA \| BusB`         |
| `ALU_ADD`   | `4'b0010`| `BusA + BusB`          |
| `ALU_SUB`   | `4'b0110`| `BusA - BusB`          |
| `ALU_PASSB` | `4'b0111`| `BusB`                 |
| `ALU_XOR`   | `4'b1000`| `BusA ^ BusB`          |
| `ALU_LSL`   | `4'b1001`| `BusA << BusB[5:0]`    |
| `ALU_LSR`   | `4'b1010`| `BusA >> BusB[5:0]`    |
| (default)   | other    | `64'h0`                |

## Sign-extension modes

`rtl/SignExtender.v` selects one of six formats:

| Mnemonic | Code     | Source bits             | Extended-to-64 rule                  | Used by         |
| -------- | -------- | ----------------------- | ------------------------------------ | --------------- |
| `SE_I`   | `3'b000` | `instr[21:10]` (imm12)  | sign-extend bit 21                   | ADDI / SUBI     |
| `SE_D`   | `3'b001` | `instr[20:12]` (imm9)   | sign-extend bit 20                   | LDUR / STUR     |
| `SE_B`   | `3'b010` | `instr[25: 0]` (imm26)  | sign-extend bit 25                   | B               |
| `SE_CB`  | `3'b011` | `instr[23: 5]` (imm19)  | sign-extend bit 23                   | CBZ             |
| `SE_MOVZ`| `3'b100` | `instr[20:5]` (imm16) + `instr[22:21]` (hw) | `{48'h0, imm16} << (hw*16)` | MOVZ            |
| `SE_NONE`| `3'b111` | —                       | `64'h0`                              | R-type, HINT    |

For B / CBZ, `NextPClogic` does the additional `<< 2` to convert from
"instructions" to bytes.

> **Known quirk:** the textbook (Patterson-Hennessy) convention is to
> *sign*-extend the I-type `imm12`, but real ARMv8 ADDI treats it as
> *unsigned*. Programs should keep `imm12` in `[0, 0x7FF]` to avoid
> divergence (top-bit-set immediates become negative 64-bit values
> here).

## Verification flow

```
                                    +test=<name> plusarg
                                              │
                                              ▼
                  ┌──────────────────────────────────────────┐
                  │ SingleCycleProc_tb (tb/SingleCycleProc_tb│
                  │   - clock generator (120 ns period)      │
                  │   - reset sequencer                      │
                  │   - $readmemh IMEM/DMEM from tb/tests/   │
                  │   - regfile zero-init (deterministic)    │
                  │   - halt-sentinel detector               │
                  │   - per-test scoreboard tasks            │
                  └──────┬───────────────────────────────────┘
                         │ hierarchical refs:
                         │   uut.imem.mem[]
                         │   uut.dmem.memBank[]
                         │   uut.rf.registers[]
                         ▼
                  +---------------------+
                  |     singlecycle     |  DUT
                  +---------------------+
```

Each regression test is two files in `tb/tests/` plus a scoreboard:

| File                                       | Purpose                                |
| ------------------------------------------ | -------------------------------------- |
| `<name>.imem.hex`                          | Instruction memory contents (`$readmemh`) |
| `<name>.dmem.hex`                          | Initial data memory contents (`$readmemh`) |
| `scoreboard_<name>` task in TB             | Architectural-state asserts            |

Halt sentinel: every program ends with `B .` (`0x14000000`). The
testbench detects this via `uut.nextpc` look-ahead and snapshots
`MemtoRegOut` from the cycle of the last real instruction (before
the halt's `mem2reg = 0` makes `MemtoRegOut == aluout` of a `B`).

### Current regression coverage

The suite is split into **integration tests** (multi-feature flows),
**focused tests** (one verification axis each), and **edge-case tests**
(corner-condition stress). Every test also gets a per-cycle pass from
the [SVA checker](VERIFICATION.md#assertion-layer). See
[`docs/VERIFICATION.md`](VERIFICATION.md) for the full matrix and
strategy.

| Test         | Class       | Exercises                                                                |
| ------------ | ----------- | ------------------------------------------------------------------------ |
| `program1`   | integration | LDUR, ORR, AND, CBZ taken/untaken loop, ADD, SUB, B (negative offset), STUR, MemtoReg path |
| `program2`   | integration | LDUR, ORR, STUR, ADD/SUB with XZR (validates XZR-as-zero semantics), MemtoReg reload |
| `program3`   | integration | LDUR, EOR, ADDI, SUBI, STUR/LDUR round-trip                              |
| `program4`   | integration | LDUR, LSLV, LSRV (data-processing 2-source op2 sub-decode)               |
| `program5`   | integration | LDUR, NOP (HINT), CMP (SUBS alias to XZR), state-invariance              |
| `arith`      | focused     | Every ALU op back-to-back: ADD, SUB, AND, ORR, EOR, ADDI, SUBI, LSLV, LSRV |
| `memory`     | focused     | LDUR/STUR round-trip, base-register + **negative imm9 offset**, overwrite + reload |
| `branch`     | focused     | CBZ taken/untaken, B forward and backward, **PC-flow** + dead-code skip  |
| `immediate`  | focused     | **MOVZ at all four hw positions**, ADDI, SUBI, 64-bit-constant composition |
| `edge_xzr`   | edge        | XZR architectural contract: writes invisible, reads zero on both ports   |
| `edge_chain` | edge        | Back-to-back dependent ADDI/SUB/ADD; regfile negedge-write / posedge-read |
| `edge_imm`   | edge        | imm9 boundaries (-256, +248), imm12 boundaries (0x7FF), `SUBI XZR, #1`   |
| `cov_regs`   | coverage    | Writes a distinct value to X0 and X14..X30 — closes the destination-register coverage gap surfaced by `make coverage` |

**189 checks across 13 tests, all PASS in baseline (176 functional + 13
SVA roll-ups).** Functional coverage is **100.0% across every bin
group** (opcode, ALU op, sign-ext mode, branch outcome, memory access,
writeback path, destination register); see
[`COVERAGE.md`](COVERAGE.md) for the auto-generated report.

## Future work

* ~~SystemVerilog assertions in a sibling checker module~~ ✅ done
  (`tb/assertions/cpu_sva.sv`, 10 invariants, see
  [`VERIFICATION.md`](VERIFICATION.md#assertion-layer)).
* ~~Python assembler to emit `.imem.hex` from ARMv8 source~~ ✅ done
  (`tools/assemble.py`, with self-test + round-trip, see
  [`TOOLS.md`](TOOLS.md)).
* ~~Coverage layer (instruction-mix, branch-taken/untaken, sign-ext modes)~~
  ✅ done (`tb/coverage/cpu_cov.sv` + `tools/coverage_summary.py`,
  see [`COVERAGE.md`](COVERAGE.md)).
* More assertions: `LSL/LSR` shift amount in `[0, 63]`,
  branch-target-must-be-imm-derived, no write to `registers[31]` if a
  strict-XZR mode is desired.
* Additional instructions:
  - Genuine `LSL/LSR (immediate)` via UBFM bitfield logic
  - `MOVK` (move-keep, complements MOVZ)
  - `ANDS` / `TST`, status flags, `B.cond`
  - `BL` / `RET` once a link register / stack model is added
* Constrained-random stimulus + cross-coverage (e.g. opcode × Rd ×
  branch-outcome).
* Optional FPGA bring-up notes (Tang Nano / ULX3S).
