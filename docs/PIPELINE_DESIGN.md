# 5-Stage Pipeline — Design Doc

This is the design for the pipelined version of the CPU. The
single-cycle implementation (`rtl/`) stays in the repo and becomes the
**reference model** — same ISA, same regression, same architectural
results, but one instruction every cycle.

The pipelined version (`rtl_pipe/`) splits that single combinational
path into five stages and adds the three glue modules that pipelining
demands: forwarding unit, hazard detection unit, and a flush
controller.

## Sprint status

| Sprint | Description | State | Outcome |
|--------|-------------|-------|---------|
| A | Scaffold (pipeline regs, top, TB, branch flush) | **Done** | 1 / 13 tests green on the pipelined DUT (`cov_regs` — no RAW deps). All 13 / 13 still green on single-cycle. Found and fixed Bug #10 (BUBBLE = `B .` self-perpetuated flush). |
| B | Forwarding unit (EX/MEM + MEM/WB → EX) | Pending | Expected to bring back ≥ 10 / 13 tests (everything except those with load-use hazards). |
| C | Load-use stall + (refinement of) branch flush | Pending | Expected to bring all 13 / 13 existing tests green on both DUTs. |
| D | Pipeline-specific tests + pipe-SVA + pipe-coverage | Pending | New `pipe_*` tests, 11 microarchitectural assertions, hazard-bin coverage. |
| E | CPI report + PIPELINE.md + diagrams + README polish | Pending | `tools/cpi_report.py`, `docs/CPI.md`, updated diagrams. |

### Sprint A concrete results (current state)

```text
== single-cycle ==                   == pipelined (Sprint A) ==
13 / 13 PASS                         1 / 13 PASS
                                     12 / 13 FAIL  (all root-caused to
                                                    missing forwarding
                                                    or load-use stall)
```

| Test          | SC | PP Sprint A | Reason for PP failure (if any) |
|---------------|----|-------------|--------------------------------|
| cov_regs      | ✅ | ✅          | No RAW deps; no LDUR; no branches → exercises the pipeline shell only. |
| program5      | ✅ | partial (6/8) | NOP/CMP test; sufficient distance between writers and readers. The two failures are X1/X2 readback values where `LDUR` is too close to its consumer. |
| immediate     | ✅ | partial (8/10) | MOVZ ladder works (all source XZR); the final two ORR-of-prior-MOVZ checks fail (RAW). |
| arith / edge_chain / edge_xzr / edge_imm / memory / program1..4 | ✅ | ❌ | RAW deps everywhere — Sprint B will turn these green. |
| branch        | ✅ | partial (6/12) | Flush logic verified working: `PC 0x28 NOT visited` PASSES (dead-code after forward B was speculatively fetched at IF but **not** committed at WB). Failures inside the loop body are downstream of an unforwarded RAW. |
| program1      | ✅ | ❌ (watchdog) | Loop-heavy program; without forwarding the loop exit condition reads stale, infinite loop. |

The breakdown above is the verification story for Sprint A in one
sentence: **the pipeline shell is correct (flush works, halt detect
works, scoreboards integrate, both DUTs running side by side); the
only failures are the ones forwarding will fix.**

```text
            +-----+   +-----+   +-----+   +-----+   +-----+
   PC ─►    | IF  ├─► | ID  ├─► | EX  ├─► | MEM ├─► | WB  ├─► regfile
            +-----+   +-----+   +-----+   +-----+   +-----+
                  IF/ID     ID/EX     EX/MEM     MEM/WB
                  reg       reg       reg        reg
                              ▲ rs1/rs2 read
                              ▼ forwarded operands
                          +-----------+
                          | Forwarding|  from EX/MEM.rd, MEM/WB.rd
                          +-----------+
                              ▲
                              │
                          +-----------+
                          | Hazard    |  stall PC + IF/ID on load-use
                          | Detect    |
                          +-----------+

   Branch resolved at EX → 2 in-flight instructions flushed on taken.
```

---

## 1. Goals & non-goals

**Goals.**

1. Same ISA and architectural behaviour as the single-cycle CPU.
   Every existing test in `tb/tests/` must pass against the
   pipelined RTL with no changes to the test programs themselves
   (only the testbench halt-detection and PC-trace logic change).
2. Correct handling of every hazard class the supported ISA can
   produce:
   * RAW dependencies (forward from EX/MEM and MEM/WB)
   * Load-use (one-cycle stall, then forward)
   * Branch / control hazards (flush IF/ID and ID/EX on taken)
   * STUR using a freshly-written value (forward into MEM stage)
   * XZR contract preserved: forwarded value is suppressed when the
     source is `Rd == 31` so reads of X31 still see zero.
3. Verification infrastructure that proves both the *architectural*
   equivalence and the *microarchitectural* correctness:
   * Scoreboards reused as-is (they check committed state).
   * New SVA module `tb/assertions/pipe_sva.sv` for stall / flush /
     forwarding invariants.
   * Coverage extended with hazard-type bins.
   * Hazard-targeted test programs.
   * CPI / throughput comparison vs the single-cycle reference.

**Non-goals (deliberate scope cuts).**

* Branch prediction. Static "predict not taken" is enough to make
  the verification interesting and the design textbook-tractable.
* Out-of-order or superscalar issue. Single-issue in-order.
* Precise-exception machinery, status flags, BL/RET. Roadmap items
  for the next iteration.
* FPGA bring-up. Adding pipeline registers alone tightens the
  critical path significantly — the next sprint after this one.

---

## 2. Layout decision: keep single-cycle in the repo

The single-cycle CPU isn't deleted — it earns its place as the
reference model. Concretely:

```
rtl/                              ← unchanged (single-cycle)
rtl_pipe/                         ← new (5-stage)
  ├── PipelinedProc.v             top — wires the 5 stages + glue
  ├── IFID_reg.v                  pipeline registers
  ├── IDEX_reg.v
  ├── EXMEM_reg.v
  ├── MEMWB_reg.v
  ├── ForwardingUnit.v            new control block
  ├── HazardDetect.v              new control block
  ├── FlushControl.v              new control block (or fold into top)
  └── (reuses)
       ALU.v, RegisterFile.v, SignExtender.v,
       SingleCycleControl.v, InstructionMemory.v,
       DataMemory.v, NextPClogic.v
                                   ← these stay identical; the *fabric*
                                     changes, the individual blocks
                                     don't (regfile gets one extra
                                     write port behaviour: write at
                                     posedge if RegWr, with WB-stage
                                     data — same as today).

tb/
  ├── SingleCycleProc_tb.sv       ← unchanged
  ├── PipelinedProc_tb.sv         ← new, adapted scoreboards
  ├── assertions/
  │     ├── cpu_sva.sv            ← reused (still binds to the DUT,
  │                                  same architectural invariants)
  │     └── pipe_sva.sv           ← new (microarchitectural)
  └── coverage/
        ├── cpu_cov.sv            ← reused; sample at WB stage
        │                            instead of IF stage
        └── pipe_cov.sv           ← new (hazard-type bins)
```

`make regress` runs both DUTs against the shared test suite; the
report shows two PASS/FAIL columns.

---

## 3. Pipeline-register contents

Each stage-to-stage register is its own module so the testbench can
hierarchically reference its fields. Reset clears all control bits
to "no-op", which is the natural "bubble" representation.

### IF/ID register

| Field             | Width | Purpose                                  |
|-------------------|-------|------------------------------------------|
| `instruction`     | 32    | Instruction word from IMEM               |
| `pc_plus_4`       | 64    | Sequential next-PC, used downstream      |
| `pc`              | 64    | The PC of *this* instruction (debug + branch target) |
| `valid`           | 1     | Clear on reset / flush; freezes on stall |

### ID/EX register

| Field             | Width | Purpose                                  |
|-------------------|-------|------------------------------------------|
| `rs1`             | 5     | Source register A address                |
| `rs2`             | 5     | Source register B address                |
| `rd`              | 5     | Destination register address             |
| `rs1_data`        | 64    | RegFile read port A value (forwarded later) |
| `rs2_data`        | 64    | RegFile read port B value (forwarded later) |
| `extimm`          | 64    | Sign-extended immediate                  |
| `pc_plus_4`       | 64    | For branch-target calc                   |
| `aluctrl`         | 4     | Decoded ALU op                           |
| `alusrc`          | 1     | EX-stage control                         |
| `branch / unc_b`  | 2     | EX-stage control                         |
| `memread/memwrite/mem2reg/regwrite` | 4 | M+WB-stage control       |
| `signop`          | 3     | Diagnostic only, fed to SVA              |
| `instruction`     | 32    | For coverage opcode classification at commit |
| `valid`           | 1     | Cleared by flush / hazard insertion      |

### EX/MEM register

| Field             | Width | Purpose                                  |
|-------------------|-------|------------------------------------------|
| `aluout`          | 64    | ALU result; also = mem address           |
| `rs2_data_fwd`    | 64    | Store data, already forwarded            |
| `rd`              | 5     |                                          |
| `branch_taken`    | 1     | Final OR'd branch decision (B uncond OR (branch AND zero)) |
| `branch_target`   | 64    | pc_plus_4 + (extimm << 2)                |
| `memread/memwrite/mem2reg/regwrite` | 4 |                                |
| `instruction`     | 32    | For coverage at commit                   |
| `valid`           | 1     |                                          |

### MEM/WB register

| Field             | Width | Purpose                                  |
|-------------------|-------|------------------------------------------|
| `aluout`          | 64    | For ALU writeback                        |
| `mem_data`        | 64    | LDUR result                              |
| `rd`              | 5     |                                          |
| `mem2reg`         | 1     | Selects between aluout and mem_data      |
| `regwrite`        | 1     |                                          |
| `instruction`     | 32    | For coverage at commit                   |
| `valid`           | 1     |                                          |

`instruction` is forwarded through every register to make the
SystemVerilog testbench, SVA, and coverage layer able to identify
"the instruction at the WB stage right now" — that's the unit of
commit, and what scoreboards/coverage should track.

---

## 4. Forwarding unit

Inputs:

* `EX_MEM.rd`, `EX_MEM.regwrite`, `EX_MEM.aluout`
* `MEM_WB.rd`, `MEM_WB.regwrite`, `MEM_WB.wb_value` (mux of aluout/mem_data)
* `ID_EX.rs1`, `ID_EX.rs2`

Outputs: `ForwardA[1:0]`, `ForwardB[1:0]`.

```
forwardA =
    (EX_MEM.regwrite && EX_MEM.rd != 5'd31 && EX_MEM.rd == ID_EX.rs1) ? 2'b10
  : (MEM_WB.regwrite && MEM_WB.rd != 5'd31 && MEM_WB.rd == ID_EX.rs1
       && !(EX_MEM.regwrite && EX_MEM.rd != 5'd31 && EX_MEM.rd == ID_EX.rs1)) ? 2'b01
  : 2'b00;
```

The `EX_MEM` source has priority because it carries the *more
recent* writer. The `rd != 31` guard preserves the XZR contract: a
write targeting X31 must never be forwarded, because the
architectural value of X31 is always zero. This is one of the bug
classes the new SVA layer's assertions will police.

A third forwarding mux feeds the MEM stage's store data (so a
`STUR Xn, ...` can use the value of an instruction that hasn't
written back yet):

```
EX_MEM.rs2_data_fwd =
    (MEM_WB.regwrite && MEM_WB.rd != 5'd31
        && MEM_WB.rd == EX_MEM.rs2) ? MEM_WB.wb_value
                                     : EX_MEM.rs2_data;
```

(Equivalent ways to express this — some textbooks resolve it as a
mux at the entrance to DMEM.WriteData. I'll prefer the
mux-in-EX-stage form so it lives next to the rest of the forwarding
logic.)

---

## 5. Hazard detection — load-use stall

The only hazard the forwarding network cannot cover is a load
followed *immediately* by a use of its result, because the load's
data isn't available until end-of-MEM (one cycle later than
ALU-result forwarding can deliver it).

```
load_use_hazard =
    ID_EX.memread &&
    (ID_EX.rd == IF_ID.rs1 || ID_EX.rd == IF_ID.rs2);
```

On a load-use hazard:

1. Freeze PC (don't accept the next instruction).
2. Freeze IF/ID (re-decode the same instruction next cycle).
3. Insert a bubble in ID/EX (clear control bits → no-op).

After one stalled cycle, the load's data is in MEM/WB and ordinary
forwarding handles it.

Note: For STUR, the value being stored is the *second* operand
(`rs2`), and ARMv8 STUR uses `instruction[4:0]` as `Rt` (the
register being read for the store data). The `rs2` field in
ID/EX is the appropriate one; the hazard equation as written
covers STUR correctly.

---

## 6. Branch / control hazards

### Branch resolution stage

**Decision: resolve in EX.** Three reasons:

1. The ALU's `Zero` flag is exactly what CBZ needs; computing it
   one stage earlier (ID) would mean duplicating ALU comparison
   logic. Cost: 2-cycle flush penalty per taken branch instead of 1.
2. The existing single-cycle ALU is reused unchanged.
3. Standard textbook choice; matches the patterns the assertions
   and the coverage groups are designed for.

### Flush on branch taken

When EX detects the branch is taken (uncond_branch OR (branch AND zero)):

* Set `flush_IFID = 1` — clear IF/ID.valid.
* Set `flush_IDEX = 1` — clear ID/EX.valid (kill the just-decoded inst).
* Redirect PC to `EX/MEM.branch_target` on next posedge.

"Clearing valid" means setting all control bits (regwrite, memread,
memwrite, branch, uncond_branch) to 0 so the stage acts as a NOP
until something real arrives.

### Halt handling

Halt sentinel `B .` is an *unconditional taken branch to self* in
the pipelined model. The testbench detects halt by watching the
MEM/WB stage:

```
halt = MEM_WB.valid && MEM_WB.instruction == 0x14000000;
```

After halt commits, the testbench drains the pipeline for 4 more
cycles to clear any in-flight bubbles, snapshots final
architectural state, runs the scoreboard. The current
"snapshot MemtoRegOut just before halt" pattern adapts directly
(snapshot when `MEM_WB.instruction` becomes the halt opcode).

---

## 7. SystemVerilog assertions

### Reused from `cpu_sva` (still apply, unchanged)

The 10 existing assertions all check architectural invariants and
remain valid against the WB-stage signals (which is where
architectural commit happens). Wire them to MEM/WB-stage outputs
rather than DUT internals.

### New: `tb/assertions/pipe_sva.sv` (microarchitectural)

| ID  | Invariant |
|-----|-----------|
| P1  | On stall, `IF_ID.instruction` equals its value from the previous cycle. |
| P2  | On flush, the flushed pipeline-register's `valid` is 0 next cycle. |
| P3  | A bubble (`valid=0` in any stage) never asserts `regwrite=1` or `memwrite=1`. |
| P4  | Forwarding never picks a source with `rd == 31` (XZR write-suppression). |
| P5  | Forwarding never picks a source with `regwrite == 0`. |
| P6  | When `EX/MEM.regwrite && MEM/WB.regwrite && both target same rs`, EX/MEM source wins (priority). |
| P7  | When a load-use hazard is detected, exactly one stall cycle is inserted. |
| P8  | On branch-taken, both IF/ID and ID/EX get flushed (their `valid` becomes 0). |
| P9  | A taken branch never produces a write to architectural state from the two flushed slots. |
| P10 | No two cycles in a row see the same instruction commit at WB (would mean replay/replication). |
| P11 | PC monotonicity in absence of branches: `PC_next == PC + 4` unless a branch committed in the prior cycle. |

P3 / P4 / P5 are the ones that catch the typical pipeline
microarchitecture bugs (a stale bubble accidentally regwriting,
forwarding leak from a flushed slot, etc.).

---

## 8. Coverage extensions

The existing 7 bin groups in `cpu_cov.sv` remain (sampled at the WB
stage to track *committed* instructions). New file
`tb/coverage/pipe_cov.sv` adds:

| Group              | Bins                                                |
|--------------------|-----------------------------------------------------|
| Hazard type        | none, EX_FWD_A, EX_FWD_B, MEM_FWD_A, MEM_FWD_B, DOUBLE_FWD, LOAD_USE_STALL |
| Stall reason       | NONE, LOAD_USE                                      |
| Flush reason       | NONE, BRANCH_TAKEN                                  |
| Branch outcome × pipe | TAKEN_FLUSHED, NOT_TAKEN_NO_FLUSH               |
| Pipeline fullness  | FULL (all 5 stages valid), DRAINING (≥ 1 invalid)   |

The hazard-type and stall-reason coverage are the headliners: if
the regression doesn't exercise `LOAD_USE_STALL` and the four
forwarding bins, it has not actually verified the pipeline.

---

## 9. Hazard-targeted test programs

New `.s` files under `tb/tests/`. Names start with `pipe_` so the
single-cycle regression can optionally include or skip them with a
wildcard.

| Test              | Targets                                              |
|-------------------|------------------------------------------------------|
| `pipe_raw.s`      | Back-to-back dependent ALU ops (`ADD X2,X1,X1` followed by `ADD X3,X2,X2`). Should exercise EX/MEM-stage forwarding. |
| `pipe_double_fwd.s` | Two-deep dependency: result is consumed two cycles later (MEM/WB forwarding case). |
| `pipe_loaduse.s`  | `LDUR X1, [XZR]` immediately followed by `ADD X2,X1,X1`. Must produce 1 stall cycle. |
| `pipe_stur_fwd.s` | `ADD X1,...` then `STUR X1, [XZR, #0]` — forwarding into the MEM stage. |
| `pipe_branch_taken.s` | A `CBZ` with the zero condition known to fire — verify flush, verify the two skipped slots produce no architectural side-effect. |
| `pipe_branch_nottaken.s` | A `CBZ` known to fall through — verify *no* flush, no spurious bubbles. |
| `pipe_xzr_fwd.s`  | A `SUBS XZR, X1, X2` (= CMP) followed by a use of X31. Forwarding logic must NOT forward; X31 should still read as zero. |
| `pipe_back_to_back_branch.s` | Two branches in succession. Tests flush-on-flush sanity. |

Each gets a `scoreboard_pipe_<name>` task that checks the same
architectural state the existing scoreboards check, plus reads the
new coverage counters to assert the hazard was actually exercised:

```systemverilog
task automatic scoreboard_pipe_loaduse;
    check_reg(2, 64'h..., "X2 = X1+X1 after load-use stall");
    if (uut.u_pipe_cov.cov_stall_LOAD_USE == 0)
        checks_fail++;  // didn't actually exercise the hazard
endtask
```

This closes the loop: *the test isn't passing unless the hazard
was both correctly handled and observably triggered*.

---

## 10. CPI / throughput comparison

New target `make compare-cpi`:

```text
For each test in tb/tests/:
   single-cycle: cycles_sc = scoreboard reports `cycle_count`
   pipelined:    cycles_pp = same field, pipelined TB
   instrs       = cycles_sc                      # single-cycle is 1:1
   cpi_sc       = 1.000  (definitional)
   cpi_pp       = cycles_pp / instrs

Aggregate:
   total instrs across all tests
   total cycles across all tests (per DUT)
   speedup = cycles_sc / cycles_pp
   IPC_pp  = 1 / cpi_pp
```

`tools/cpi_report.py` produces `docs/CPI.md`:

```markdown
| Test          | Instrs | SC cycles | PP cycles | PP CPI | Speedup |
|---------------|-------:|----------:|----------:|-------:|--------:|
| arith         | 13     | 13        | 17        | 1.31   | 0.76×   |
| branch        | 19     | 19        | 28        | 1.47   | 0.68×   |  ← branches hurt CPI
| edge_chain    | 11     | 11        | 12        | 1.09   | 0.92×   |
| program1      | 70     | 70        | 75        | 1.07   | 0.93×   |
| ...           |        |           |           |        |         |
| **Aggregate** | 192    | 192       | ~230?     | ~1.20  | ~0.83×  |
```

(Numbers above are illustrative — they'll come from the actual run.
The single-cycle takes a fixed 60ns per cycle; the pipelined version
in steady-state would be ~12ns/cycle once the critical path is
properly cut. The CPI report only reports cycle counts; the
*time* speedup story is the next sprint after this one.)

A useful subtlety: the per-test CPI breakdown also tells you
**which tests stress the pipeline most**. `branch` is expected to
be the worst (every taken branch costs 2 bubbles); `arith` and
`edge_chain` should be near 1.0 once forwarding is right.

---

## 11. Suggested execution sprints

A breakdown so each step lands a green CI:

### Sprint A — Scaffold + bubbles only (no hazard handling)
Create all four pipeline registers, the new top, the new
testbench, the halt detection. **No forwarding, no stalling, no
flushing.** Several existing tests will fail (those with RAW
dependencies, load-use, taken branches); document expected
failures, leave them in the regression log. Deliverable: a
pipelined CPU that passes `cov_regs`, `arith` (because there are no
back-to-back RAWs after the first few?), maybe `program4`.

### Sprint B — Forwarding unit
Add forwarding paths. Most RAW-dependent tests now pass:
`arith`, `edge_chain`, `program{1,2,3,5}`, `immediate`.

### Sprint C — Load-use stall + branch flush
Add the hazard detection unit (load-use → stall) and the flush
controller (branch taken → flush IF/ID + ID/EX). Now everything in
the existing single-cycle regression passes.

### Sprint D — Pipeline-specific tests + SVA + coverage
Add `pipe_*` test programs, `tb/assertions/pipe_sva.sv`,
`tb/coverage/pipe_cov.sv`. Run failure injection to confirm each
new assertion fires under a deliberate break.

### Sprint E — CPI metrics + docs + polish
`tools/cpi_report.py`, `docs/CPI.md`, `docs/PIPELINE.md` (the
"what was built" mirror of this design doc), update README and
ARCHITECTURE diagrams to add a 5-stage section.

Each sprint ends with `make regress` + `make coverage` green on
both DUTs.

---

## 12. Risks & how to mitigate

| Risk | Mitigation |
|------|-----------|
| Subtle forwarding-priority bug (MEM/WB beats EX/MEM when it shouldn't) | SVA P6 fires every cycle both writers target the same rs. |
| Bubble accidentally writing to regfile / memory | SVA P3. Failure injection (manually set `regwrite=1` in a bubble during dev) confirms it catches. |
| Stale instruction in IF/ID after stall (re-decoded with wrong rs1/rs2) | SVA P1; also a `pipe_loaduse.s` scoreboard explicitly compares the instruction that *should* have re-entered ID. |
| Branch flushes the wrong slot (off-by-one in flush logic) | SVA P8 + P9; `pipe_branch_taken.s` checks that the architectural state from the flushed slots really didn't land. |
| Single-cycle reference inadvertently changed during the refactor | `rtl/` is touched by zero of this work. CI runs single-cycle regression first and short-circuits if it goes red. |
| XZR contract broken by forwarding | SVA A8/A9 (already present) + new P4. The `pipe_xzr_fwd.s` test exercises the exact pattern. |

---

## 13. Open decisions (need user input before Sprint A starts)

1. **Branch resolution stage.** Recommended: **EX (2-cycle flush
   penalty)**. Cheaper to implement, matches textbook diagrams, and
   the verification story is clearer. Alternative: ID stage with
   early-compare hardware (1-cycle penalty) — more interesting
   talking point but the implementation is significantly more
   involved.

2. **Keep single-cycle running in the same regression?**
   Recommended: **yes**, so `make regress` shows both columns
   passing the same tests. This is what makes the CPI comparison
   meaningful. Alternative: replace single-cycle entirely.

3. **Sprint cadence.** Recommended: **sprint-by-sprint with
   review at each green-CI checkpoint** (A through E above).
   Alternative: one big push (riskier; the failure injection /
   debugging stories from intermediate sprints are exactly the
   "verification thinking" content the README would want to
   preserve, so going incrementally has narrative value too).

4. **Pipeline-aware coverage at IF stage or WB stage?**
   Recommended: **sample at WB (commit)**, with a separate
   coverage group recording how many *fetched* instructions were
   later flushed. This way the coverage report reflects what the
   program actually did, not what got squashed.
