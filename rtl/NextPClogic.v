`timescale 1ns / 1ps
// =====================================================================
//  NextPClogic
// ---------------------------------------------------------------------
//  Computes the next-PC value for the current cycle: either PC + 4
//  (normal sequential fetch) or PC + (sign-extended branch
//  displacement * 4), depending on the branch control signals.
//
//  Inputs
//    CurrentPC    [63:0] Architectural PC value driving fetch.
//    SignExtImm64 [63:0] Sign-extended immediate from the sign
//                        extender (`imm26` for B, `imm19` for CBZ).
//                        Both formats deliver displacements in
//                        instructions, hence the <<2 to bytes here.
//    Branch              Conditional branch enable (CBZ).
//    ALUZero             ALU zero flag (CBZ tests Rt via PassB).
//    Uncondbranch        Unconditional branch enable (B).
//
//  Output
//    NextPC       [63:0] CurrentPC + 4 or CurrentPC + (imm << 2).
//
//  Assumptions
//    * Purely combinational, no clock.
//    * Branch + Uncondbranch are mutually-exclusive in the control
//      truth table; if both were asserted, Uncondbranch wins via
//      the `|` collapse in the select expression.
//    * imm << 2 is computed in 64-bit, so the small upper bits of
//      imm26 / imm19 sign-extension are preserved.
// =====================================================================
module NextPClogic(NextPC, CurrentPC, SignExtImm64, Branch, ALUZero, Uncondbranch);

    input  [63:0] CurrentPC, SignExtImm64;
    input         Branch, ALUZero, Uncondbranch;
    output [63:0] NextPC;

    // Branch taken if EITHER:
    //  * conditional Branch was asserted AND the ALU said Zero, OR
    //  * Uncondbranch was asserted.
    wire take_branch = (Branch & ALUZero) | Uncondbranch;

    assign NextPC = CurrentPC + (take_branch ? (SignExtImm64 << 2) : 64'd4);

endmodule
