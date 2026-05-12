`timescale 1ns / 1ps
// =====================================================================
//  cpu_sva  --  Assertion / invariant checker for `singlecycle`
// ---------------------------------------------------------------------
//  Bound into the DUT via tb/sva_bind.sv so the testbench, the RTL,
//  and the assertion layer stay separate compilation units. Every
//  assertion is an immediate procedural check inside an
//  `always @(posedge CLK)` block — that pattern compiles cleanly under
//  every Icarus-Verilog version we care about (it avoids `assert
//  property` concurrent-assertion grammar that some Icarus builds do
//  not parse). When a check fails, the module:
//      1. prints a `[SVA_FAIL]` line with the assertion ID, the
//         simulation time, and the offending signal value(s),
//      2. increments `assert_fail_count` (visible to the testbench
//         via hierarchical reference: `uut.u_sva.assert_fail_count`),
//      3. counts each evaluation in `assert_total` so the testbench
//         can report a coverage-style "N evaluations, 0 violations"
//         summary at the end of each test.
//
//  None of the assertions are tautological — each one was either:
//      (a) catching an X-propagation we already saw and fixed during
//          earlier sprints (so the test acts as a regression-lock), or
//      (b) covering an architectural invariant any DV engineer would
//          write against a fresh CPU RTL.
//
//  Assertion catalogue
//  -------------------
//    A1  PC alignment             currentpc[1:0] == 2'b00
//    A2  NextPC alignment         nextpc[1:0]    == 2'b00
//    A3  Mem RD/WR mutex          !(memread & memwrite)
//    A4  Control vector !X        all 1-bit control signals defined
//    A5  ALUCtrl !X               aluctrl[3:0] is fully defined
//    A6  SignOp  !X               signop[2:0]  is fully defined
//    A7  ExtImm  !X               sign-extender output has no X bits
//    A8  XZR-on-port-A is zero    rm==31 -> regoutA == 0
//    A9  XZR-on-port-B is zero    rn==31 -> regoutB == 0
//    A10 WB data !X when wr=1     regwrite=1 -> MemtoRegOut has no X
//
//  A4-A7 and A10 are X-checks that protect downstream logic from any
//  newly-introduced control path that forgets to drive its outputs.
//  A1/A2 protect the PC update path. A3 catches a control-decoder
//  bug class. A8/A9 nail down the XZR architectural contract.
// =====================================================================
module cpu_sva (
    input              CLK,
    input              resetl,
    input      [63:0]  currentpc,
    input      [63:0]  nextpc,
    input      [63:0]  regoutA,
    input      [63:0]  regoutB,
    input      [63:0]  extimm,
    input      [63:0]  MemtoRegOut,
    input      [ 4:0]  rm,
    input      [ 4:0]  rn,
    input              regwrite,
    input              memread,
    input              memwrite,
    input              branch,
    input              uncond_branch,
    input              alusrc,
    input              mem2reg,
    input              reg2loc,
    input      [ 3:0]  aluctrl,
    input      [ 2:0]  signop
);

    // ------------------------------------------------------------------
    //  Counters exposed via hierarchical reference to the testbench.
    //  The TB resets to a fresh simulator process per test, so these
    //  re-initialise from the initial block automatically.
    // ------------------------------------------------------------------
    integer assert_fail_count;
    integer assert_total;

    initial begin
        assert_fail_count = 0;
        assert_total      = 0;
    end

    // ------------------------------------------------------------------
    //  All checks fire at the same instant — posedge CLK, after combo
    //  has settled for the cycle and after reset is released. Per
    //  Tabby-style DV convention, every check increments `assert_total`
    //  whether or not it fires, so the final ratio reads as
    //      "N evaluations, 0 violations"
    //  which is the standard "every cycle covered" sanity proof.
    // ------------------------------------------------------------------
    always @(posedge CLK) begin
        if (resetl) begin

            // ------ A1: PC word-aligned ------------------------------
            assert_total = assert_total + 1;
            if (currentpc[1:0] !== 2'b00) begin
                $display("[SVA_FAIL] A1_PC_ALIGN @%0t: currentpc=0x%016h",
                         $time, currentpc);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A2: NextPC word-aligned --------------------------
            // Catches a broken NextPClogic shift (`<<2` missing) or a
            // misaligned imm26/imm19 branch literal.
            assert_total = assert_total + 1;
            if (nextpc[1:0] !== 2'b00) begin
                $display("[SVA_FAIL] A2_NEXTPC_ALIGN @%0t: nextpc=0x%016h",
                         $time, nextpc);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A3: MemRead / MemWrite mutex ---------------------
            assert_total = assert_total + 1;
            if (memread === 1'b1 && memwrite === 1'b1) begin
                $display("[SVA_FAIL] A3_MEM_MUTEX @%0t: memread=1, memwrite=1",
                         $time);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A4: Control vector is fully defined --------------
            // Reduction-XOR of a vector is X iff any bit is X. We rely
            // on `===` so 1'bz also trips the check.
            assert_total = assert_total + 1;
            if ((^{regwrite, memread, memwrite, branch, uncond_branch,
                   alusrc,   mem2reg, reg2loc}) === 1'bx) begin
                $display(
                    "[SVA_FAIL] A4_CTRL_NOT_X @%0t: rw=%b mr=%b mw=%b b=%b ub=%b as=%b m2r=%b r2l=%b",
                    $time, regwrite, memread, memwrite, branch,
                    uncond_branch, alusrc, mem2reg, reg2loc);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A5: ALUCtrl is fully defined ---------------------
            assert_total = assert_total + 1;
            if ((^aluctrl) === 1'bx) begin
                $display("[SVA_FAIL] A5_ALUCTRL_NOT_X @%0t: aluctrl=%b",
                         $time, aluctrl);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A6: SignOp is fully defined ----------------------
            assert_total = assert_total + 1;
            if ((^signop) === 1'bx) begin
                $display("[SVA_FAIL] A6_SIGNOP_NOT_X @%0t: signop=%b",
                         $time, signop);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A7: SignExtender output is fully defined ---------
            // Regression-lock: an earlier version of SignExtender
            // returned X for R-type & HINT (no default case). The
            // SE_NONE mode now drives 0, but we keep the assertion.
            assert_total = assert_total + 1;
            if ((^extimm) === 1'bx) begin
                $display("[SVA_FAIL] A7_EXTIMM_NOT_X @%0t: extimm=0x%016h signop=%b",
                         $time, extimm, signop);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A8: XZR read on port A returns 0 -----------------
            // The register-file read mux must force X31 to zero on
            // *read*. We only check when port A is actually selecting
            // X31; the storage cell itself may carry a non-zero value
            // (write semantics are not policed here).
            assert_total = assert_total + 1;
            if (rm === 5'd31 && regoutA !== 64'h0) begin
                $display("[SVA_FAIL] A8_XZR_PORT_A @%0t: rm=31 but regoutA=0x%016h",
                         $time, regoutA);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A9: XZR read on port B returns 0 -----------------
            assert_total = assert_total + 1;
            if (rn === 5'd31 && regoutB !== 64'h0) begin
                $display("[SVA_FAIL] A9_XZR_PORT_B @%0t: rn=31 but regoutB=0x%016h",
                         $time, regoutB);
                assert_fail_count = assert_fail_count + 1;
            end

            // ------ A10: WB data fully defined when regwrite=1 -------
            assert_total = assert_total + 1;
            if (regwrite === 1'b1 && (^MemtoRegOut) === 1'bx) begin
                $display("[SVA_FAIL] A10_WB_NOT_X @%0t: regwrite=1 but MemtoRegOut=0x%016h",
                         $time, MemtoRegOut);
                assert_fail_count = assert_fail_count + 1;
            end

        end
    end

endmodule
