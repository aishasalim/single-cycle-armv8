`timescale 1ns / 1ps
// =====================================================================
//  ALU
// ---------------------------------------------------------------------
//  64-bit combinational arithmetic / logic / shift unit.
//
//  Inputs
//    BusA    [63:0] First source (typically Rn).
//    BusB    [63:0] Second source (Rm or extended immediate via the
//                   ALUSrc mux in the top level).
//    ALUCtrl [3:0]  Operation selector (see encoding below).
//
//  Outputs
//    BusW    [63:0] Operation result.
//    Zero           High when BusW == 0 (used by CBZ).
//
//  Assumptions
//    * Purely combinational — no clock input, no state.
//    * Result is always defined: unsupported ALUCtrl returns 64'h0
//      (no latched carry-over from prior cycles, no 'x' propagation).
//    * LSL/LSR amounts saturate at register width because Verilog's
//      <</>> operators on a 64-bit operand treat the shift amount
//      modulo `unsigned'(...)`; we mask BusB to [5:0] explicitly to
//      match ARMv8 LSLV/LSRV semantics (only low 6 bits matter for
//      a 64-bit operand).
// =====================================================================

// Operation encoding — kept in sync with `rtl/SingleCycleControl.v`.
`define ALU_AND   4'b0000
`define ALU_OR    4'b0001
`define ALU_ADD   4'b0010
`define ALU_SUB   4'b0110
`define ALU_PASSB 4'b0111
`define ALU_XOR   4'b1000
`define ALU_LSL   4'b1001
`define ALU_LSR   4'b1010

module ALU(BusW, BusA, BusB, ALUCtrl, Zero);

    output reg [63:0] BusW;
    input      [63:0] BusA, BusB;
    input      [ 3:0] ALUCtrl;
    output            Zero;

    always @(*) begin
        case (ALUCtrl)
            `ALU_AND:   BusW = BusA & BusB;
            `ALU_OR:    BusW = BusA | BusB;
            `ALU_XOR:   BusW = BusA ^ BusB;
            `ALU_ADD:   BusW = BusA + BusB;
            `ALU_SUB:   BusW = BusA - BusB;
            `ALU_PASSB: BusW = BusB;
            `ALU_LSL:   BusW = BusA << BusB[5:0];
            `ALU_LSR:   BusW = BusA >> BusB[5:0];
            default:    BusW = 64'h0;
        endcase
    end

    assign Zero = (BusW == 64'b0);

endmodule
