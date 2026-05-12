`timescale 1ns / 1ps
// =====================================================================
//  SignExtender
// ---------------------------------------------------------------------
//  Extracts the per-format immediate field from the lower 26 bits of
//  the instruction word and sign-extends it to 64 bits.
//
//  Inputs
//    Input [25:0]  instruction[25:0]  (a superset of every encoded
//                                      immediate field).
//    Ctrl  [2:0]   Format selector (`SE_*` codes below).
//
//  Output
//    BusImm [63:0] Sign-extended immediate.
//
//  Per-format detail
//  -----------------
//    SE_I   I-type (ADDI, SUBI):
//             immediate = instruction[21:10]      (imm12)
//             extend bit = instruction[21]
//             NOTE: ARMv8 ADDI uses an UNSIGNED imm12. This module
//             sign-extends instead (Patterson-Hennessy teaching
//             convention). Programs should keep imm12 in [0, 0x7FF]
//             to avoid surprises (top-bit-set immediates become
//             negative 64-bit values here).
//
//    SE_D   D-type (LDUR, STUR):
//             immediate = instruction[20:12]      (imm9, signed)
//             extend bit = instruction[20]
//             Used as a byte offset; negative offsets are supported.
//
//    SE_B   B-type (B):
//             immediate = instruction[25:0]       (imm26, signed)
//             extend bit = instruction[25]
//             NextPClogic shifts left 2 to convert to byte offset.
//
//    SE_CB  CB-type (CBZ, CBNZ):
//             immediate = instruction[23:5]       (imm19, signed)
//             extend bit = instruction[23]
//             NextPClogic shifts left 2 to convert to byte offset.
//
//    SE_MOVZ MOVZ wide-immediate (zero-extended, hardware-shifted):
//             imm16     = instruction[20: 5]
//             hw[1:0]   = instruction[22:21]
//             result    = ({48'h0, imm16}) << (hw * 16)
//             Used by `MOVZ Xd, #imm16, LSL #(hw*16)`. Lets a program
//             materialise an arbitrary 64-bit constant by composing
//             four MOVZ + three ORR.
//
//    SE_NONE / any other: result is 64'h0. Driven for R-type and
//             HINT instructions so the sign-extender output is
//             deterministic (eliminates X-propagation through the
//             unused ALUSrc-mux branch).
//
//  Assumptions
//    * Purely combinational — no clock, no state.
//    * Default (`Ctrl` unmatched) returns 0 rather than 'x'.
//    * MOVZ shift amount is one of {0, 16, 32, 48}; encoded as
//      `{hw[1:0], 4'b0000}` for a 6-bit shifter input.
// =====================================================================
`define SE_I     3'b000
`define SE_D     3'b001
`define SE_B     3'b010
`define SE_CB    3'b011
`define SE_MOVZ  3'b100
`define SE_NONE  3'b111

module SignExtender(BusImm, Input, Ctrl);

    output [63:0] BusImm;
    input  [25:0] Input;
    input  [ 2:0] Ctrl;

    wire extBit;

    assign extBit =
        (Ctrl == `SE_I)  ? Input[21] :   // imm12 sign bit
        (Ctrl == `SE_D)  ? Input[20] :   // imm9  sign bit
        (Ctrl == `SE_B)  ? Input[25] :   // imm26 sign bit
        (Ctrl == `SE_CB) ? Input[23] :   // imm19 sign bit
        1'b0;

    // MOVZ helpers: zero-extended imm16, hw-driven shift amount.
    wire [63:0] movz_imm16  = {48'h0, Input[20:5]};
    wire [ 5:0] movz_shift  = {Input[22:21], 4'b0000};

    assign BusImm =
        (Ctrl == `SE_I)    ? {{52{extBit}}, Input[21:10]} :
        (Ctrl == `SE_D)    ? {{55{extBit}}, Input[20:12]} :
        (Ctrl == `SE_B)    ? {{38{extBit}}, Input[25: 0]} :
        (Ctrl == `SE_CB)   ? {{45{extBit}}, Input[23: 5]} :
        (Ctrl == `SE_MOVZ) ? (movz_imm16 << movz_shift)   :
        64'h0;

endmodule
