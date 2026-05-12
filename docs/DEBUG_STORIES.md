# Debug Stories

Two extended post-mortems for the bugs in this project that taught
the most. The shorter, mechanical bugs (`is_dtype` dangling output,
Makefile circular dep, etc.) live in `docs/BUG_LOG.md`; this file is
the long version of the ones that mattered.

Each story follows the same four-section shape:

1. **Symptom** — what the failing run actually said.
2. **Investigation** — what I looked at, in what order, and why.
3. **Root cause** — the one-line summary that was true all along.
4. **The structural fix** — the part of the verification environment
   that now catches this class of bug *before* a human sees it again.

---

## Story 1 — `DataMemory.ReadData` was undefined for one cycle

> _The SVA layer's first run found a real X-propagation bug. This is
> the canonical story of why assertion-based verification pays for
> itself before it pays for itself._

### Symptom

After Week 4 (adding `tb/assertions/cpu_sva.sv`), the very first
regression run flagged every test:

```
[SVA_FAIL] A10_WB_NOT_X @180000: regwrite=1 but MemtoRegOut=0xXXXXXXXXXXXXXXXX
[FAIL] 1 SVA violations across 14 evaluations
RESULT: edge_imm FAILED (8/9 checks passed, 1 failed)
```

The scoreboard's architectural checks (`check_reg`, `check_mem`,
`check_memtoreg`) were all green — register file and DMEM had the
right values. But the moment we started watching `MemtoRegOut` bit
by bit, the first instruction of every test was poisoning it.

### Investigation

Step 1: **what is A10 actually checking?**

```verilog
if (regwrite === 1'b1 && (^MemtoRegOut) === 1'bx) begin
    $display("[SVA_FAIL] A10_WB_NOT_X @%0t: regwrite=1 but MemtoRegOut=0x%016h",
             $time, MemtoRegOut);
```

Reduction-XOR of a vector is `x` iff any bit is `x`. So at least one
bit of the writeback data has gone undefined while regwrite is
asserted.

Step 2: **when does it fire?**

Adding `[INFO]` prints around the failure pinned it to the *first*
post-reset cycle. After that, every cycle was clean.

Step 3: **what could the first-cycle instruction even be?**

```bash
$ head -3 tb/tests/edge_imm.imem.hex
@0
910803E2   // 0x00: ADDI X2, XZR, #0x200   (base = 0x200)
F84003E3   // 0x04: LDUR X3, [X2, #0]
```

`ADDI`, not a load. So `mem2reg` is 0 — the writeback mux feeds
from `aluout`, not `readData`. The `readData` value shouldn't
matter. And yet A10 was reporting it as the corrupt input.

Step 4: **so what's `readData`?**

```verilog
// rtl/DataMemory.v
output reg [63:0] ReadData;
initial begin
    for (i = 0; i < MEM_DEPTH_BYTES; i = i + 1) memBank[i] = 8'h0;
    // ↑ no `ReadData = ...` line.
end
```

There it was. The output register was never initialised, so it sat
at `'x` at time 0. The `MemtoRegOut = mem2reg ? readData : aluout`
ternary should mux it away when `mem2reg=0`, **but Verilog conditional
operators on bit-vectors are bit-wise pessimistic when one side has
`x`s**. iverilog's evaluator decided some bits of the result were
unknowable even with `mem2reg=0`, and the assertion fired.

### Root cause

A registered output without an `initial` value is `'x` until first
write. In a one-cycle CPU the very first load hasn't happened yet
when the first non-load instruction commits — so the unwritten
`ReadData` is what the WB mux sees, and Verilog's lenient
*architectural* semantics ("`mem2reg=0`, so we don't care") differ
from its strict *simulator-state* semantics ("the input is `x`, so
the output partially is too").

### The structural fix

One line in `rtl/DataMemory.v`:

```diff
 initial begin
     for (i = 0; i < MEM_DEPTH_BYTES; i = i + 1) memBank[i] = 8'h0;
+    ReadData = 64'h0;
 end
```

After: every test went green, and `A10_WB_NOT_X` records `~14–20`
clean evaluations per test.

### Why it stays fixed

* `A10_WB_NOT_X` is now a permanent regression gate. Any future
  refactor that leaves any other WB-feeding register uninitialised
  fails the same way, in the same place, immediately.
* The bug + its catch were both authored by the same engineer in
  the same week, and *that's the point*: the assertion was written
  against an architectural invariant ("if you say you're writing,
  the value you're writing must be defined"), not against the
  particular bug. The bug just happened to be the first violation
  the simulator could find. This is the textbook argument for
  assertion-based DV — buy the safety net once, get every bug in
  the class for free.

---

## Story 2 — A hand-encoded `STUR` wrote to address 0 instead of 0x10

> _The bug that motivated `tools/assemble.py`. Cheap in absolute
> terms; expensive as a measure of "how many of these are hiding
> in tests I haven't read carefully?"_

### Symptom

`program3`'s scoreboard expected `MEM[0x10]` to be all-ones at the
end of the test (a STUR of `X9 = 0xFFFFFFFFFFFFFFFF` to that
address). Instead:

```
[FAIL] MEM[0x10] (final state): got 0x0000000000000000,
                                expected 0xFFFFFFFFFFFFFFFF
[FAIL] MEM[0x00] (init): got 0xFFFFFFFFFFFFFFFF,
                         expected 0x0000000000000000
```

Two checks failed: the location that *should* have been written
was untouched, and a different location was now all-ones. The
total energy was conserved — the data was real, it just landed in
the wrong place.

### Investigation

Step 1: **which instruction caused it?**

By the symptom pattern (STUR-shaped: a write went to the wrong
address) the offending opcode was almost certainly the one STUR in
the program. Cross-checked by reading the instruction listing
alongside `+verbose=1` cycle trace.

Step 2: **decode the encoding by hand.**

The instruction at the suspicious PC was `0xF80003E3`:

```
F80003E3 = 1111_1000_0000_0000_0000_0011_1110_0011
            ^^^^^^^^^^^                 ^^^^^ ^^^^^
            opcode=11111000000          Rn=11111(XZR) Rt=00011(X3)
                       ^^^^^^^^^
                       imm9=00000_0000 = 0
```

So this `STUR` is writing X3 to `[XZR, #0]` — i.e., `MEM[0x00]`. To
hit `MEM[0x10]` we needed `imm9 = 0x10`, which makes the bottom 16
bits `0_0001_0000_0_0000_011 = 0x103E3`, so the corrected
instruction is `0xF80103E3`.

The diff between the buggy and correct version is one nibble:

```
buggy:    F8 00 03 E3
correct:  F8 01 03 E3
           ^^
           imm9[8:1]
```

### Root cause

A single-character typo when hand-encoding the immediate. Nothing
about the RTL was wrong; the test vector was simply lying about
what it was doing.

### The structural fix

A bug fix that just edits the `.hex` file goes back into the same
hand-encoding loop that produced the bug. The deeper fix was
`tools/assemble.py`, written in Week 6 to make the hand-encoding
step unnecessary.

The Python assembler:

* Takes a readable source file (`tb/tests/<name>.s`) and emits a
  byte-equivalent `.imem.hex`. The earlier hand-coded tests stay
  hand-coded for historical authenticity, but three of them
  (`arith`, `immediate`, `edge_chain`) now have `.s` companions
  that re-assemble to identical machine code. The
  `make asm-roundtrip` target re-checks that equivalence.
* Has its own self-test against 30 known encodings
  (`make asm-selftest`), so a regression in the encoder also fails
  loudly and in isolation. The very encodings that took the
  longest to hand-debug — `LDUR X5, [X2, #-256]`,
  `MOVZ X4, #0xFFFF, LSL #48`, `B .` — are in that table.
* Refuses to emit anything if a label is missing or a displacement
  overflows its bit-field, so an instruction class of bug ("I
  miscounted instructions in this branch displacement") becomes a
  compile error rather than a wrong-place write.

### Why it stays fixed

* New tests are written in `.s`. The 19-instruction `cov_regs.s`
  test added in Week 7 ("close the destination-register coverage
  gap") was written by typing readable assembly, not by counting
  nibbles. `make coverage` then jumped from 74.6% overall to 100%.
* `make asm-roundtrip` is a pre-commit gate: it asserts the
  assembler still emits the same machine code as the trusted
  hand-encoded baseline. Drift in either direction (a buggy
  refactor of `assemble.py`; an undocumented change to one of the
  baseline hex files) shows up immediately.
* The class of bug — "wrong-place memory access from a typo in the
  immediate" — also remains catchable downstream: the per-test
  `check_mem(...)` assertions inspect the *destination* address,
  so an assembler bug that wrote to the wrong place would still
  fail loudly with the same message that originally identified
  this one.

---

## Pattern across both stories

Both bugs were one-line fixes. The interesting part isn't the fix —
it's that **the verification environment now catches the entire
class** of which each bug was an instance:

| Bug class                         | Caught at the source by    | Caught at the regression by |
|-----------------------------------|----------------------------|------------------------------|
| Uninitialised registered output   | SVA A10_WB_NOT_X (plus A4–A7 for control signals) | every test, every cycle |
| Hand-encoded instruction typo     | `tools/assemble.py` (won't emit invalid encodings) | `make asm-roundtrip` |
| Decoder doesn't recognise an opcode | `cov.op.OTHER` non-zero in `make coverage` | next regression |
| Off-by-one branch displacement    | Assembler computes `label_addr − pc`; no human nibble counting | each `make asm` |

This is what a verification-first hardware project looks like in
practice: every bug closes a class, not an instance.
