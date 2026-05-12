# Bug Log

A running list of bugs found during development. Each entry has a
symptom (what looked wrong), a root cause, the fix, and a one-line
lesson for next time. The bugs are listed in roughly the order they
were found.

The goal of this document is twofold:

1. **Authenticity.** Real hardware projects find real bugs. Showing the
   debugging story is more credible than a clean repo that pretends
   everything worked first time.
2. **Coverage check.** Most entries below note "this is now caught by
   the verification environment" — explicitly mapping each bug to the
   assertion or scoreboard that would catch it on a second occurrence.

---

## Bug #1 — Dangling `is_dtype` output on the control module

| Field    | Value |
| -------- | ----- |
| Symptom  | `iverilog -Wall` flagged a control output port that was declared but not connected at the singlecycle top level. |
| Severity | Low (code smell, not a functional failure). |
| Root cause | Leftover from an earlier decoding scheme; the signal was never used in the datapath. |
| Fix      | Removed the `is_dtype` output declaration from `rtl/SingleCycleControl.v`. |
| Caught by today | The same `-Wall` lint pass via `make lint`. |
| Lesson   | Synthesizable interfaces shouldn't carry dangling outputs — they confuse readers and tooling. |

## Bug #2 — Makefile circular dependency on the build directory

| Field    | Value |
| -------- | ----- |
| Symptom  | `make build` failed with `Circular build/sim.out <- build dependency dropped` and `No such file or directory`. |
| Severity | Medium (the build was broken from a clean checkout). |
| Root cause | `$(BUILD_DIR)` was declared as an order-only prerequisite of `$(SIM_BIN)`, but the directory's own rule transitively depended on the binary path. |
| Fix      | Inlined `mkdir -p $(BUILD_DIR)` into the `$(SIM_BIN)` recipe; removed the directory-as-target rule. |
| Caught by today | Any clean build (`make clean && make build`) — the regression flow exercises this. |
| Lesson   | Don't declare directories as Make targets; create them inside the recipe that needs them. |

## Bug #3 — `MemtoRegOut` snapshot read as `'x` at halt

| Field    | Value |
| -------- | ----- |
| Symptom  | The "final result" scoreboard check for `program1` printed `MemtoRegOut = 0x........XX...XX` even though the architectural register state was correct. |
| Severity | Medium (false-failure of an otherwise-correct test). |
| Root cause | When the PC advanced to `B .` (halt sentinel), the B opcode's control settings make `MemtoRegOut = aluout` of a branch instruction — meaningless data, partially `x`. By the time the testbench finished its `while` loop, the last-instruction WB result had already been overwritten by the halt cycle. |
| Fix      | Detect the halt one cycle in advance via a look-ahead on `uut.nextpc`; snapshot `MemtoRegOut` at the moment the *previous* (real) instruction is still driving the bus. |
| Caught by today | A `check_memtoreg(...)` task in `scoreboard_*` that consumes the snapshot rather than the live signal. |
| Lesson   | When defining halt sentinels, decide up front which architectural-state probe is valid at the halt-detection point — and which needs a look-ahead. |

## Bug #4 — Control unit driving `1'bz` on unused signals (`x`-propagation)

| Field    | Value |
| -------- | ----- |
| Symptom  | Subtle `x`-bits showing up downstream of the ALUSrc mux during branch instructions, occasionally `x`-poisoning `MemtoRegOut`. |
| Severity | High (latent — could mask correctness on certain instruction mixes; would have failed any future SVA layer immediately). |
| Root cause | Several `casez` branches in `control` assigned `mem2reg = 1'bz` and similar `z` values for "don't care" control bits. `z` propagates through Verilog conditional operators as `x` once a non-z driver tries to combine it. |
| Fix      | Replaced every `1'bz` with explicit `1'b0` or `1'b1`; moved safe defaults to the top of the `always @*` block so every branch only needs to override what differs. |
| Caught by today | SVA `A4_CTRL_NOT_X`, `A5_ALUCTRL_NOT_X`, `A6_SIGNOP_NOT_X`. |
| Lesson   | Drive every control signal in every branch. `1'bz` belongs on bus pads, not inside a synchronous decoder. |

## Bug #5 — SignExtender undefined for R-type / HINT instructions

| Field    | Value |
| -------- | ----- |
| Symptom  | The ALU's B-input read as `'x` on cycles whose instruction had no immediate (R-type, NOP). The data was unused by the ALU (`ALUSrc=0`), but the `x`-value still polluted assertions. |
| Severity | High (latent — same class as Bug #4). |
| Root cause | The original `SignExtender` had four explicit cases (I / D / B / CB) and no default — so non-matching `Ctrl` values returned `'x`. |
| Fix      | Added `SE_NONE = 3'b111` mode that drives the result to `64'h0`. Updated control to drive `signop = SE_NONE` for R-type and HINT. |
| Caught by today | SVA `A7_EXTIMM_NOT_X`. |
| Lesson   | Combinational logic must have a defined output for every legal input. Default to a deterministic value, never to "implicit" `x`. |

## Bug #6 — `STUR` encoding off-by-one in `program3`

| Field    | Value |
| -------- | ----- |
| Symptom  | `program3` scoreboard reported `MEM[0x10] = 0`, expected `0xFFFFFFFFFFFFFFFF`. |
| Severity | Medium (false-failure due to a test-vector bug, not RTL). |
| Root cause | The hand-encoded instruction `0xF80003E3` had `imm9 = 0`, meaning `MEM[0x00]` not `MEM[0x10]`. The instruction should have been `0xF80103E3` (`imm9 = 0x10`). |
| Fix      | Corrected the encoding in `tb/tests/program3.imem.hex`. |
| Caught by today | The scoreboard's `check_mem(0x10, ...)` check. |
| Lesson   | Hand-encoding ARMv8 is error-prone. Track this as motivation for the Python assembler in `docs/ARCHITECTURE.md`'s roadmap. |

## Bug #7 — Regression script incompatible with macOS Bash 3.2

| Field    | Value |
| -------- | ----- |
| Symptom  | `tools/run_regression.sh` failed with `mapfile: command not found`. |
| Severity | Medium (the regression flow was broken on the maintainer's primary dev machine). |
| Root cause | macOS ships with Bash 3.2 by default; `mapfile` is a Bash-4 builtin. The script also had unbound-variable issues under `set -u`. |
| Fix      | Replaced `mapfile` with a portable `while IFS= read -r f` loop; guarded the array dereferences against empty input. |
| Caught by today | `make regress` on macOS. |
| Lesson   | Don't assume Bash 4 in scripts that ship as part of a portable repo. |

## Bug #8 — `$readmemh` "not enough words" warning on every test

| Field    | Value |
| -------- | ----- |
| Symptom  | Every test emitted `Not enough words in the file for the requested range [0:1023]` from `$readmemh`. Cosmetic but noisy. |
| Severity | Low (cosmetic; suggested the loader was confused about file extent). |
| Root cause | `$readmemh` by default expects the file to fill the entire target memory; it warns when it sees fewer words than the memory holds. |
| Fix      | Added an explicit `@0` directive at the top of every `tb/tests/*.imem.hex` to mark a partial load starting at address 0. |
| Caught by today | None — but no warning means it stays caught. |
| Lesson   | When using `$readmemh` to preload partial memories, always include an explicit `@<addr>` even if the address is 0. |

## Bug #9 — `DataMemory.ReadData` uninitialised → `x`-propagation on first cycle (caught by SVA)

| Field    | Value |
| -------- | ----- |
| Symptom  | After adding the SVA layer, `A10_WB_NOT_X` fired on every test's first post-reset cycle — `MemtoRegOut` had `x` bits even when the executing instruction was an ADDI (i.e., `mem2reg = 0`). |
| Severity | High (latent — would have stayed invisible until a real X-aware downstream consumer was added, e.g., a coverage monitor or a property check). |
| Root cause | `output reg [63:0] ReadData` in `rtl/DataMemory.v` was never initialised. After the `initial` block zeroed `memBank` it left `ReadData` at the simulator default of `'x`. On the first posedge active region, `MemtoRegOut = mem2reg ? readData : aluout` was being evaluated *before* the cycle's NBA could update `ReadData`, and iverilog's pessimistic ternary evaluation on `'x`-laden inputs let some bits leak even with `mem2reg = 0`. |
| Fix      | Added `ReadData = 64'h0;` to the `initial` block in `rtl/DataMemory.v`. |
| Caught by today | SVA `A10_WB_NOT_X`. |
| Lesson   | **Every registered output needs a reset value.** This is exactly the class of bug an assertion-based verification layer is meant to catch on the first run — and it did. The fix is one line; the value of catching it is being unable to write code reviewers will trust in a hardware role.|

---

## Bug #10 — Pipeline bubble encoded as `B .` self-perpetuated flush

| Field    | Value |
| -------- | ----- |
| Symptom  | First run of the pipelined DUT (`make sim_pipe TEST=cov_regs`) tripped the watchdog after 100 000 cycles with no halt sentinel reached. Verbose trace showed an oscillating pipeline: every even cycle had a real instruction in IF/ID, every odd cycle had a bubble, and the PC ping-ponged between `0x0` and `0x4`. Nothing ever made it past EX. |
| Severity | High (the pipelined DUT couldn't terminate ANY program). Found on Sprint A's first end-to-end run. |
| Root cause | The bubble-representation chosen for the pipeline registers was `0x14000000` — the `B .` (branch-to-self) opcode, picked because it matches the IMEM safe-default for un-programmed words. But `B .` is an **unconditional branch**: when the bubble's instruction word reached the ID-stage control decoder, it produced `uncond_branch = 1`. The EX stage then read that as "branch taken", which flushed IF/ID and ID/EX back to a bubble, which reached the EX stage the next cycle and again read as "branch taken". A perpetual flush loop. |
| Fix      | Switched the bubble to the architectural NOP encoding `0xD503201F` (HINT #0). Verified the existing `OPCODE_HINT` case in `rtl/SingleCycleControl.v` leaves every control bit at its zero default (no regwrite, no memwrite, **no branch, no uncond_branch**). After the fix, the first test (`cov_regs`) ran to halt in 29 cycles and passed all 18 architectural checks. |
| Caught by today | Two layers: (1) the per-test watchdog tripped immediately so this never escaped Sprint A; (2) Sprint D will add SVA P11 (PC monotonicity absent branches) which would have caught the symptom on cycle 2 of any run. The bug is also impossible to re-introduce by accident because the bubble representation is now centralised in a single macro at the top of `rtl_pipe/IFID_reg.v`, with a multi-line comment explicitly warning against using `B .`. |
| Lesson   | A "no-op" representation has to be no-op for **every** downstream consumer, not just the architectural-effect path. `regwrite = 0` and `memwrite = 0` are not enough — `branch = 0` and `uncond_branch = 0` are equally load-bearing in a pipelined microarchitecture. When picking sentinel encodings, walk through every decoder branch they will hit and confirm "no effect" at each stop. |

---

## How the SVA layer is itself verified

Catching real bugs is the strongest evidence the assertions work, but
two more sanity checks back it up:

1. **Coverage signal.** Every test's per-test log ends with
   `[PASS] N SVA evaluations, 0 violations` where N is the cycle
   count. A test that completes without exercising the assertion path
   would be visibly suspicious (it would print `0 evaluations`).
2. **Failure injection.** During Week 4 development, the STUR control
   case was temporarily mutated to drive both `memread = 1` and
   `memwrite = 1`. Running `vvp build/sim.out +test=memory` against
   the mutated RTL produced:
   ```
   [SVA_FAIL] A3_MEM_MUTEX @660000: memread=1, memwrite=1
   [SVA_FAIL] A3_MEM_MUTEX @780000: memread=1, memwrite=1
   [SVA_FAIL] A3_MEM_MUTEX @1380000: memread=1, memwrite=1
       [FAIL] 3 SVA violations across 100 evaluations
   RESULT: memory FAILED (11/12 checks passed, 3 failed)
   ```
   Three violations matching the three STURs in the test — confirming
   the assertion fires *exactly* when the invariant is broken and the
   per-test regression gate goes red.
