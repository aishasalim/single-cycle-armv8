# Waveform Walkthroughs

Three signature flows traced cycle-by-cycle directly from
`make sim VERBOSE=1` output and the architectural state after each
instruction commits. Every PC, opcode, and post-commit register value
in the tables below is what the SystemVerilog testbench actually
observes — not a hand-drawn approximation.

The same traces can be opened in GTKWave (`make wave TEST=<name>`,
which loads `results/<name>.vcd`) for full-signal exploration. The
walkthroughs here exist to give a fast read of what the datapath is
doing at each interesting cycle without firing up a viewer.

---

## 1. Branch flow — `tb/tests/branch.s`

The branch test exercises every PC-update path in the CPU exactly
once: CBZ-not-taken (fall through), B-backward (a loop), CBZ-taken
(loop exit), and B-forward (skip dead code).

**Program (annotated):**

```asm
0x00: LDUR   X1, [XZR, #0x00]   ; X1 = 3   (loop counter, from MEM[0])
0x04: LDUR   X9, [XZR, #0x08]   ; X9 = 1   (step)
0x08: ADD    X3, XZR, XZR       ; X3 = 0   (accumulator init)
0x0C: CBZ    X1, +4             ; if X1==0  jump to 0x1C
0x10: ADD    X3, X3, X9         ;   X3 += X9     (loop body)
0x14: SUB    X1, X1, X9         ;   X1 -= X9
0x18: B      -3                 ;   back to 0x0C
0x1C: CBZ    X3, +2             ; X3 != 0, falls through
0x20: ADDI   X4, XZR, #0x42     ; X4 = 0x42      (untaken-CBZ path)
0x24: B      +2                 ; jump forward to 0x2C
0x28: ADDI   X4, XZR, #0xFF     ; (dead code — must never execute)
0x2C: B .                       ; halt
```

**Cycle trace** (architectural PC at each posedge, the instruction
fetched at that PC, and whichever post-commit register changed; the
"cyc" values come straight from the `+verbose=1` log):

| cyc | PC     | Instr      | Mnemonic         | Branch outcome    | Post-commit state           |
|----:|--------|------------|------------------|-------------------|------------------------------|
|   4 | `0x00` | `F84003E1` | `LDUR X1,...`    | NO_BRANCH         | X1 ← 3 (loop count)          |
|   5 | `0x04` | `F84083E9` | `LDUR X9,...`    | NO_BRANCH         | X9 ← 1 (step)                |
|   6 | `0x08` | `8B1F03E3` | `ADD X3,XZR,XZR` | NO_BRANCH         | X3 ← 0 (accumulator)         |
|   7 | `0x0C` | `B4000081` | `CBZ X1,+4`      | **CBZ_NOT_TAKEN** | X1=3 ≠ 0, fall through       |
|   8 | `0x10` | `8B090063` | `ADD X3,X3,X9`   | NO_BRANCH         | X3 ← 1                       |
|   9 | `0x14` | `CB090021` | `SUB X1,X1,X9`   | NO_BRANCH         | X1 ← 2                       |
|  10 | `0x18` | `17FFFFFD` | `B -3`           | **B_TAKEN** ←     | next PC = 0x0C (loop top)    |
|  11 | `0x0C` | `B4000081` | `CBZ X1,+4`      | CBZ_NOT_TAKEN     | X1=2 ≠ 0                     |
|  12 | `0x10` | `8B090063` | `ADD X3,X3,X9`   | NO_BRANCH         | X3 ← 2                       |
|  13 | `0x14` | `CB090021` | `SUB X1,X1,X9`   | NO_BRANCH         | X1 ← 1                       |
|  14 | `0x18` | `17FFFFFD` | `B -3`           | B_TAKEN ←         | next PC = 0x0C               |
|  15 | `0x0C` | `B4000081` | `CBZ X1,+4`      | CBZ_NOT_TAKEN     | X1=1 ≠ 0                     |
|  16 | `0x10` | `8B090063` | `ADD X3,X3,X9`   | NO_BRANCH         | X3 ← 3                       |
|  17 | `0x14` | `CB090021` | `SUB X1,X1,X9`   | NO_BRANCH         | X1 ← 0                       |
|  18 | `0x18` | `17FFFFFD` | `B -3`           | B_TAKEN ←         | next PC = 0x0C               |
|  19 | `0x0C` | `B4000081` | `CBZ X1,+4`      | **CBZ_TAKEN** →   | X1==0, next PC = 0x1C        |
|  20 | `0x1C` | `B4000043` | `CBZ X3,+2`      | CBZ_NOT_TAKEN     | X3=3 ≠ 0                     |
|  21 | `0x20` | `91010BE4` | `ADDI X4,XZR,#42`| NO_BRANCH         | X4 ← 0x42                    |
|  22 | `0x24` | `14000002` | `B +2`           | B_TAKEN →         | next PC = **0x2C, skips 0x28** |
|  23 | `0x2C` | `14000000` | `B .`            | halt sentinel     | testbench captures pre-halt  |

**Key observations:**

* `0x28` is on the PC-flow blacklist in `scoreboard_branch` —
  `check_pc_not_visited(0x28, ...)`. The cycle trace and the
  `pc_visited` bitmap both confirm the assembler-generated
  `B +2` actually skips it.
* The CBZ at `0x0C` runs **four times** (3 not-taken + 1 taken),
  matching `cov.br.CBZ_NOT_TAKEN` and `cov.br.CBZ_TAKEN` counts in
  `docs/COVERAGE.md`.
* The pre-halt `MemtoRegOut` snapshot at cyc=22 captures
  the `B +2` cycle's ALU result before halt drives `mem2reg=0` and
  `MemtoRegOut` becomes `x` — this is the bug-#3 fix described in
  `docs/BUG_LOG.md` working in production.

---

## 2. Load/store flow — `tb/tests/memory.s`

A round-trip: load → modify in registers → store → load back. The
walkthrough focuses on the first STUR/LDUR pair, which is the path
DV teams care about most.

**Program (excerpt — first eight cycles):**

```asm
0x00: LDUR X1, [XZR, #0x00]   ; X1 = MEM[0x00]  = 0xDEAD_BEEF_CAFE_BABE
0x04: LDUR X2, [XZR, #0x08]   ; X2 = MEM[0x08]  = 0x1234_5678_9ABC_DEF0
0x08: STUR X1, [XZR, #0x18]   ;            MEM[0x18] <- X1
0x0C: STUR X2, [XZR, #0x20]   ;            MEM[0x20] <- X2
0x10: LDUR X3, [XZR, #0x18]   ; X3 = MEM[0x18]  (== X1, round-trip proof)
0x14: LDUR X4, [XZR, #0x20]   ; X4 = MEM[0x20]  (== X2, round-trip proof)
0x18: ADDI X5, XZR, #0x20     ; X5 = 0x20       (base pointer)
0x1C: LDUR X6, [X5, #-8]      ; X6 = MEM[X5-8] = MEM[0x18]  (negative imm9)
```

**Cycle trace with control-vector snapshot** (the rows that
matter — `cov.mem.LOAD`/`STORE`/`NEITHER` add up to 8 here):

| cyc | PC     | Mnemonic         | memread | memwrite | mem2reg | ALU result (addr) | DMEM action            |
|----:|--------|------------------|--------:|---------:|--------:|-------------------|------------------------|
|   4 | `0x00` | `LDUR X1,...`    | **1**   | 0        | **1**   | `0x00`            | read MEM[0x00] → X1    |
|   5 | `0x04` | `LDUR X2,...`    | **1**   | 0        | **1**   | `0x08`            | read MEM[0x08] → X2    |
|   6 | `0x08` | `STUR X1,...`    | 0       | **1**    | 0       | `0x18`            | write X1 → MEM[0x18]   |
|   7 | `0x0C` | `STUR X2,...`    | 0       | **1**    | 0       | `0x20`            | write X2 → MEM[0x20]   |
|   8 | `0x10` | `LDUR X3,...`    | **1**   | 0        | **1**   | `0x18`            | read MEM[0x18] → X3    |
|   9 | `0x14` | `LDUR X4,...`    | **1**   | 0        | **1**   | `0x20`            | read MEM[0x20] → X4    |
|  10 | `0x18` | `ADDI X5,...`    | 0       | 0        | 0       | `0x20` (no mem)   | (regfile only)         |
|  11 | `0x1C` | `LDUR X6,[X5-8]` | **1**   | 0        | **1**   | `X5−8 = 0x18`     | **negative imm9 path** |

**Key observations:**

* `memread` and `memwrite` are never both 1 — this is what SVA `A3`
  is checking every cycle (see `tb/assertions/cpu_sva.sv`).
* `mem2reg` tracks `memread` exactly for these eight cycles: the
  writeback mux feeds from DMEM when (and only when) we loaded.
* The `LDUR X6, [X5, #-8]` at cyc=11 is the negative-imm9 path. The
  sign-extender sees `signop=SE_D` and extends `imm9=0x1F8` (= −8)
  to `0xFFFF_FFFF_FFFF_FFF8`; the ALU adds it to X5=0x20 and lands
  on 0x18. This is the path that protects the test against the
  Bug #6-class of hand-encoding mistakes — see
  `docs/DEBUG_STORIES.md` for the story.

---

## 3. Immediate / `MOVZ` cascade — `tb/tests/immediate.s`

Building a 64-bit constant the canonical ARMv8 way: four MOVZs at
four `hw` shift positions plus three ORRs.

**Program (full):**

```asm
0x00: MOVZ X1, #0x1234              ; LSL #0
0x04: MOVZ X2, #0x5678, LSL #16
0x08: MOVZ X3, #0xABCD, LSL #32
0x0C: MOVZ X4, #0xFFFF, LSL #48
0x10: ADDI X5, X1, #0x100
0x14: SUBI X6, X1, #1
0x18: ORR  X7, X1, X2               ; low half  combined
0x1C: ORR  X8, X3, X4               ; high half combined
0x20: ORR  X9, X7, X8               ; full 64-bit constant
0x24: B .
```

**Cycle trace with sign-extender output and ALU result:**

| cyc | PC     | Mnemonic                    | signop    | extimm (BusB after ALUSrc mux) | ALU result                       | Rd  | Post-commit register      |
|----:|--------|-----------------------------|-----------|---------------------------------|-----------------------------------|-----|----------------------------|
|   4 | `0x00` | `MOVZ X1, #0x1234`          | `SE_MOVZ` | `0x0000_0000_0000_1234`         | PASSB → `0x0000_0000_0000_1234`   | X1  | X1 = `0x..._1234`          |
|   5 | `0x04` | `MOVZ X2, #0x5678, LSL #16` | `SE_MOVZ` | `0x0000_0000_5678_0000`         | PASSB → `0x0000_0000_5678_0000`   | X2  | X2 = `0x..._5678_0000`     |
|   6 | `0x08` | `MOVZ X3, #0xABCD, LSL #32` | `SE_MOVZ` | `0x0000_ABCD_0000_0000`         | PASSB → `0x0000_ABCD_0000_0000`   | X3  | X3 = `0x..._ABCD_..._0000` |
|   7 | `0x0C` | `MOVZ X4, #0xFFFF, LSL #48` | `SE_MOVZ` | `0xFFFF_0000_0000_0000`         | PASSB → `0xFFFF_0000_0000_0000`   | X4  | X4 = `0xFFFF_..._0000`     |
|   8 | `0x10` | `ADDI X5, X1, #0x100`       | `SE_I`    | `0x0000_0000_0000_0100`         | ADD  → `0x0000_0000_0000_1334`    | X5  | X5 = X1 + 0x100            |
|   9 | `0x14` | `SUBI X6, X1, #1`           | `SE_I`    | `0x0000_0000_0000_0001`         | SUB  → `0x0000_0000_0000_1233`    | X6  | X6 = X1 − 1                |
|  10 | `0x18` | `ORR  X7, X1, X2`           | `SE_NONE` | `0x0000_0000_5678_0000` (BusB)  | OR   → `0x0000_0000_5678_1234`    | X7  | X7 = X1 \| X2 (low half)   |
|  11 | `0x1C` | `ORR  X8, X3, X4`           | `SE_NONE` | `0xFFFF_0000_0000_0000` (BusB)  | OR   → `0xFFFF_ABCD_0000_0000`    | X8  | X8 = X3 \| X4 (high half)  |
|  12 | `0x20` | `ORR  X9, X7, X8`           | `SE_NONE` | `0xFFFF_ABCD_0000_0000` (BusB)  | OR   → `0xFFFF_ABCD_5678_1234`    | X9  | X9 = full 64-bit constant  |
|  13 | `0x24` | `B .`                       | `SE_B`    | (imm26=0 → ALU unused)          | (n/a)                             | —   | halt sentinel              |

**Key observations:**

* `signop=SE_MOVZ` only appears here. `cov.se.SE_MOVZ` was at zero
  in every other test in the regression; covering this bin was the
  single point of the `immediate` focused test.
* The MOVZ ladder uses `ALU_PASSB`, not `ALU_ADD` — the ALU is
  effectively a wire on these cycles, with the sign-extender doing
  all the work (`{48'h0, imm16} << (hw*16)`). This is why
  `cov.alu.PASSB` and `cov.se.SE_MOVZ` always rise together.
* The final ORR at cyc=12 writes the assembled constant
  `0xFFFF_ABCD_5678_1234` to X9. That value is also captured into
  `pre_halt_memtoreg` and checked by `check_memtoreg(...)`,
  giving a third independent witness of the same result.

---

## How to regenerate these traces

Each table above came from running:

```bash
make sim TEST=<name> VERBOSE=1 2>&1 | grep '^    cyc='
```

The `+verbose=1` plusarg makes the testbench print the per-cycle
`PC` / `instruction` pair to stdout. Architectural state is then
recovered from the test's scoreboard (which runs at end-of-test
and prints every final register value the test expects to see).

For the full signal view, open the VCD:

```bash
make sim TEST=immediate
make wave TEST=immediate
```

GTKWave will show every wire in the DUT plus the
`u_sva.assert_*` and `u_cov.cov_*` counters as time series, which
is the cleanest way to investigate a regression failure.
