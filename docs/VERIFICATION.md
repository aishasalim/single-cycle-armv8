# Verification Strategy

This document describes how the single-cycle ARMv8-style processor in
`rtl/` is verified. The goal of the verification environment is to move
beyond a "course-lab testbench" and demonstrate the patterns a real DV
engineer would use:

* **Self-checking** — every test diffs architectural state against a
  pre-computed expected value and emits `[PASS]`/`[FAIL]` lines plus a
  per-test summary. No human eyeballs the waveform to decide.
* **Parameterised stimulus** — one testbench binary plus N test
  programs, selected at runtime via a `+test=<name>` plusarg.
* **Assertion layer** — a checker module (`tb/assertions/cpu_sva.sv`)
  observes 10 invariants on every clock cycle of every test. Already
  flushed out a real RTL bug (see [`BUG_LOG.md`](BUG_LOG.md) #9).
* **Structured tests** — five integration programs, four
  category-focused programs, and three edge-case programs, so the test
  matrix maps cleanly to verification axes.
* **Automated regression** — a single `make regress` discovers all
  tests, runs them under a watchdog, captures logs, and exits non-zero
  on any failure.

The remainder of this document covers the architecture of the testbench,
the test matrix, and how to add new tests.

---

## Environment architecture

```
                              +test=<name>  +vcd=...  +timeout=...
                                          │
                                          ▼
        ┌─────────────────────────────────────────────────────────┐
        │  tb/SingleCycleProc_tb.sv                               │
        │   • clock & reset sequencer                             │
        │   • plusarg dispatch → loads .imem.hex / .dmem.hex      │
        │   • zero-init regfile + PC bitmap                       │
        │   • halt-sentinel detection (look-ahead on nextpc)      │
        │   • check_reg / check_mem / check_memtoreg              │
        │   • check_pc_at_halt / check_pc_visited / _not_visited  │
        │   • per-test scoreboard (architectural diff)            │
        └────────────────────┬────────────────────────────────────┘
                             │                       hierarchical
                             ▼                          refs
                +───────────────────────+   ─────►  +───────────────────┐
                │ singlecycle (DUT)     │           │ cpu_sva           │
                +───────────────────────+           │ (assertion layer) │
                             │                      │  10 invariants    │
                             │                      │  + fail counter   │
                             ▼                      +───────────────────┘
              results/<test>.log   results/<test>.vcd
                             │
                             ▼
                ┌────────────────────────┐
                │ tools/run_regression.sh│   ← exits non-zero on FAIL
                └────────────────────────┘
```

### Test discovery

`tools/run_regression.sh` globs `tb/tests/*.imem.hex`. To add a new
test, drop a new `<name>.imem.hex` (with optional `<name>.dmem.hex`)
into `tb/tests/` and a `scoreboard_<name>` task into
`tb/SingleCycleProc_tb.sv`. Nothing else needs editing.

### Halt detection

Every test program terminates with `0x14000000` (`B .`). The testbench
detects this by **looking ahead at `uut.nextpc`** so it can snapshot
`MemtoRegOut` *one cycle before* the halt — by the time `B` executes it
drives `mem2reg=0`, which would otherwise X-pollute the WB-result check.

### PC-flow tracking

A 1024-bit `pc_visited` bitmap is updated every posedge after reset
release:

```sv
always @(posedge CLK) begin
    if (Reset_L) pc_visited[currentPC[11:2]] <= 1'b1;
end
```

`check_pc_visited(addr, label)` and `check_pc_not_visited(addr, label)`
let a scoreboard prove things like *"the dead code after a forward `B`
was never reached"* or *"the loop body was entered at least once"*.

`check_pc_at_halt(addr, label)` checks the final PC value, which is
useful to confirm the test reached the *expected* halt sentinel rather
than wandering into some other zeroed-out word.

### Assertion layer

`tb/assertions/cpu_sva.sv` defines the `cpu_sva` checker module. The
testbench instantiates one copy as a sibling of the DUT with explicit
hierarchical-reference port connections — this is the iverilog-12
friendly equivalent of `bind singlecycle cpu_sva u_sva (.*)`, since
`bind` is not fully parsed by iverilog 12. The observability and timing
are identical to a true `bind`.

| ID    | Invariant                                                       | What a violation usually means |
| ----- | --------------------------------------------------------------- | ------------------------------ |
| A1    | `currentpc[1:0] == 0`                                           | Misaligned PC update (broken `<<2` in NextPClogic). |
| A2    | `nextpc[1:0] == 0`                                              | Misaligned branch literal or shift bug. |
| A3    | `!(memread & memwrite)`                                         | Control decoder asserts both signals (memory port hazard). |
| A4    | All 1-bit control signals defined (no `x`)                      | A control branch forgot to drive some output. |
| A5    | `aluctrl[3:0]` fully defined                                    | Unhandled opcode path through control. |
| A6    | `signop[2:0]`  fully defined                                    | Same, on the sign-extender selector. |
| A7    | Sign-extender output `extimm` fully defined                     | Missing default case in `SignExtender`. |
| A8    | `rm == 31`  ⇒ `regoutA == 0`                                    | XZR read-mux broken on port A. |
| A9    | `rn == 31`  ⇒ `regoutB == 0`                                    | XZR read-mux broken on port B. |
| A10   | `regwrite ⇒ ^MemtoRegOut !== 'x`                                | X-propagation reaching the write-back bus. |

Each assertion increments two counters that the testbench reads via
`u_sva.assert_total` and `u_sva.assert_fail_count` at end of test. A
non-zero fail count adds **directly to `checks_fail`** so the test
flips to FAIL and `make regress` exits non-zero. Every passing test
ends with a line like:

```
[SECT] SVA layer
    [PASS] 80 SVA evaluations, 0 violations
```

The "evaluations" number is the total firings across all assertions
(roughly `instr_count * 10`).

**The assertion layer found a real bug on its first run.** See
[`BUG_LOG.md`](BUG_LOG.md) #9 — uninitialised `DataMemory.ReadData`
caused X-propagation through `MemtoRegOut`. The fix is one line; the
proof is in the regression history.

---

## Verification primitives

All checks live in `tb/SingleCycleProc_tb.sv`.

| Task                                | Source of truth                    | Catches |
| ----------------------------------- | ---------------------------------- | ------- |
| `check_reg(idx, exp, label)`        | `uut.rf.registers[idx]`            | wrong reg writes, wrong write-back, RegWrite missing |
| `check_mem(addr, exp, label)`       | `uut.dmem.memBank[addr…addr+7]`    | wrong STUR, byte/endianness bugs, wrong write-enable |
| `check_memtoreg(exp, label)`        | snapshot of `MemtoRegOut` pre-halt | broken MemtoReg mux, late commits |
| `check_pc_at_halt(exp, label)`      | `currentPC` after halt             | halted at wrong address (took wrong branch path) |
| `check_pc_visited(addr, label)`     | `pc_visited` bitmap                | branch never taken, loop never entered |
| `check_pc_not_visited(addr, label)` | `pc_visited` bitmap                | dead-code reached (B forward broke), runaway PC |

All tasks update three counters (`checks_run / pass / fail`) that drive
the per-test summary banner and the regression rollup.

### Failure-injection sanity

To prove the harness fails when it should:

* **Scoreboard injection:** edit any `check_reg(...)` expected value
  in a scoreboard, rebuild, and rerun. You should see a `[FAIL]` line,
  a non-zero `RESULT: <test> FAILED` banner, and `make regress` exiting
  non-zero.
* **Assertion injection:** mutate any RTL invariant — e.g. add
  `memread = 1'b1;` inside the `OPCODE_STUR` case in `control` — and
  rerun. The SVA layer prints one `[SVA_FAIL] A3_MEM_MUTEX ...` line
  per offending cycle and the test goes FAIL. (We did this during
  Week 4 development to validate the assertion path; see
  [`BUG_LOG.md`](BUG_LOG.md) "How the SVA layer is itself verified".)

Both are documented procedures, not one-time hacks — the same way you
would mutation-test the verification environment in a real DV flow.

---

## Test matrix

### Integration tests (multi-feature, exercise interactions)

| Test       | Purpose                                                                | Instructions covered                                  | Expected result |
| ---------- | ---------------------------------------------------------------------- | ----------------------------------------------------- | --------------- |
| `program1` | Loop-driven accumulation; CBZ-loop + memory write + final LDUR through the WB path | LDUR, ORR, AND, ADD, SUB, CBZ, B-, STUR               | 7/7 checks pass |
| `program2` | Mixed-register flow ending in a final LDUR result. Validates that *all* register-file mutations stick. | LDUR, ORR, STUR, ADD/SUB with XZR                     | 7/7 checks pass |
| `program3` | EOR-mask + ADDI/SUBI + STUR/LDUR round-trip on a non-XZR offset.       | LDUR, EOR, ADDI, SUBI, STUR                           | 8/8 checks pass |
| `program4` | Register-variant shifts using the new `op2` sub-decode in `control`.   | LDUR, LSLV, LSRV                                      | 5/5 checks pass |
| `program5` | Proves NOP and CMP are architecturally invisible (CMP writes only to XZR). | LDUR, NOP (HINT 0xD503201F), CMP (SUBS-to-XZR alias) | 8/8 checks pass |

### Focused tests (one verification axis each)

| Test        | Purpose                                                          | Instructions covered                                 | Expected result    |
| ----------- | ---------------------------------------------------------------- | ---------------------------------------------------- | ------------------ |
| `arith`     | Stress every ALU operation back-to-back on a fixed pair of operands; verify both R-type and I-type ALU paths. No branches, no memory writes — isolates ALU + WB. | LDUR, ADD, SUB, AND, ORR, EOR, ADDI, SUBI, LSLV, LSRV | 13/13 functional + 1 SVA |
| `memory`    | Memory-access patterns: multi-offset LDUR, STUR + LDUR round-trip, **base-register LDUR with negative imm9**, STUR through non-XZR base, overwrite + reload. Tests data-memory invariants explicitly. | LDUR, STUR, ADDI                                     | 11/11 functional + 1 SVA |
| `branch`    | Every observable branch path: CBZ taken (loop exit), CBZ untaken (fall-through), B backward (loop body), B forward (skip dead code). Verifies **PC flow** via the visited-bitmap, not just final state. | LDUR, ADD, ADDI, SUB, CBZ, B                         | 12/12 functional + 1 SVA |
| `immediate` | Immediate generation focused on **MOVZ at all four hw positions**, plus ADDI/SUBI on a MOVZ-loaded register, plus the classic ARMv8 four-MOVZ + three-ORR pattern that builds an arbitrary 64-bit constant. | MOVZ (hw=0/16/32/48), ADDI, SUBI, ORR              | 10/10 functional + 1 SVA |

### Edge-case tests

| Test         | Purpose                                                          | Instructions covered                       | Expected result   |
| ------------ | ---------------------------------------------------------------- | ------------------------------------------ | ----------------- |
| `edge_xzr`   | Architectural XZR contract: attempted writes to X31 stay invisible; reads on both ports always return 0 (proven by SVA `A8/A9` firing on every cycle XZR is read). | LDUR, ADDI, ADD, SUB, AND, ORR, STUR       | 10/10 functional + 1 SVA |
| `edge_chain` | Back-to-back dependent arithmetic (each instruction reads what the previous one wrote). Exercises the regfile's negedge-write / posedge-read timing without any stalls. | ADDI, SUB, ADD                             | 10/10 functional + 1 SVA |
| `edge_imm`   | Boundary immediates: imm9 at +248 / -256 / -248 (signed extremes); imm12 at the max-safe 0x7FF and the boundary-crossing +1; `SUBI XZR, #1` to materialise -1 via wrap. | ADDI, SUBI, LDUR (positive and negative imm9) | 8/8 functional + 1 SVA |

**Total: 12 tests, 121 checks (109 functional + 12 SVA roll-ups). Baseline = 0 failures.**

---

## Coverage map (manual)

What the suite *intentionally* hits, by axis:

| Axis                                | Where it's exercised                                  |
| ----------------------------------- | ----------------------------------------------------- |
| Every R-type ALU op                 | `arith`, `program1..3`                                |
| Every I-type ALU op (ADDI, SUBI)    | `arith`, `immediate`, `program3`                      |
| Register-variant shifts (LSLV/LSRV) | `arith`, `program4`                                   |
| EOR                                 | `arith`, `program3`                                   |
| NOP (HINT)                          | `program5`                                            |
| CMP (SUBS-to-XZR alias)             | `program5`                                            |
| MOVZ, all 4 hw positions            | `immediate`                                           |
| LDUR with imm9 = 0                  | every test                                            |
| LDUR with imm9 > 0                  | `arith`, `memory`, `program3`                         |
| LDUR with **imm9 < 0** (signed)     | `memory` (`LDUR X6, [X5, #-8]`)                       |
| STUR through XZR                    | `program1..3`, `memory`                               |
| STUR through non-XZR base           | `memory`                                              |
| Read-after-write same address       | `memory`, `program3`                                  |
| Overwrite same address              | `memory`                                              |
| CBZ taken                           | `program1`, `branch`                                  |
| CBZ not-taken (fall-through)        | `program1`, `branch`                                  |
| B backward (negative imm26)         | `program1`, `branch`                                  |
| B forward                           | `branch`                                              |
| Halt sentinel (`B .`)               | every test                                            |
| XZR-as-zero (read)                  | `program2`, `program5`                                |
| XZR-as-sink (write)                 | `program5` (CMP)                                      |
| MemtoReg path (post-LDUR result)    | `program1..3`, `immediate`                            |
| Final-PC verification               | `arith`, `branch`                                     |
| Dead-code "not-visited" assertion   | `branch`                                              |
| XZR write-through, both read ports  | `edge_xzr` + every test (SVA A8/A9, every cycle)      |
| Back-to-back regfile read-after-write | `edge_chain`                                        |
| imm9 boundary (+248 / -256 / -248)  | `edge_imm`                                            |
| imm12 boundary (max-safe 0x7FF)     | `edge_imm`                                            |
| `SUBI XZR, #1` wrap to -1           | `edge_imm`                                            |
| Every cycle: PC alignment, mem mutex, X-freedom on control | every test (SVA A1–A7, A10) |

Gaps that are *known and intentional* (future work):

* `LDUR`/`STUR` with byte-misaligned offsets (RTL is word-granular).
* `ADDI`/`SUBI` with `imm12 > 0x7FF` — current sign-extender treats
  `imm12` as signed (textbook convention), which diverges from real
  ARMv8 unsigned semantics. Tests stay in the safe range.
* `MOVK` (move-keep). MOVZ-only constant construction is sufficient
  to demonstrate the path.
* True random / constrained-random stimulus (deferred to a coverage
  sprint; the current suite is directed-only).

---

## Adding a new test

1. Write the program in your favourite ARMv8-style mental model and
   produce machine-code hex per `docs/ARCHITECTURE.md` encoding notes.
2. Save it to `tb/tests/<name>.imem.hex` with an `@0` directive at the
   top and `14000000` (`B .`) at the bottom.
3. If the program reads initial data memory, add
   `tb/tests/<name>.dmem.hex`.
4. Add a `scoreboard_<name>` task to `tb/SingleCycleProc_tb.sv`,
   listing the architectural diffs you care about.
5. Add an `else if (test_name == "<name>") scoreboard_<name>();`
   dispatch line.
6. `make regress` — the new test is picked up automatically.

---

## Reproducibility

* **Tools**: `iverilog` (v12+), `gtkwave` (optional). No commercial
  simulator required.
* **One-shot regression**: `make regress`. Logs in `results/<name>.log`,
  waveforms in `results/<name>.vcd`.
* **Single test, with waveform**: `make sim TEST=arith && make wave TEST=arith`.
* **Failure inspection**: `make fail-summary` greps logs for `[FAIL]`.

Test pass/fail status is **deterministic**: same RTL + same hex files
⇒ same `[PASS]`/`[FAIL]` count. Any divergence is a regression.
