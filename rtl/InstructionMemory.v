`timescale 1ns / 1ps
// =====================================================================
//  InstructionMemory
// ---------------------------------------------------------------------
//  Word-addressable read-only instruction memory backing the fetch
//  stage. Contents are populated by the testbench via $readmemh
//  into the `mem` array (one 32-bit instruction per line, addressed
//  by PC[high:2]). Out-of-range or unprogrammed words read as
//  `NOP_HALT` (B-to-self, 0x14000000) so a runaway PC parks
//  deterministically instead of executing 'x'.
//
//  Inputs
//    Address [63:0]   Byte-addressed program counter (PC). Bits 1:0
//                     are ignored — instructions are word-aligned.
//
//  Outputs
//    Data    [31:0]   32-bit instruction at `Address >> 2`.
//
//  Assumptions
//    * Purely combinational read; no clock, no state machine.
//    * Memory contents are programmed AT SIMULATION SETUP by the
//      testbench, then are effectively read-only at run time.
//    * PC values outside [0, MEM_DEPTH_WORDS * 4) wrap modulo the
//      array depth so simulation stays deterministic.
//
//  Parameters
//    MEM_DEPTH_WORDS   Number of 32-bit instruction slots. Default
//                      1024 (= 4 KiB of code).
// =====================================================================
module InstructionMemory #(
    parameter integer MEM_DEPTH_WORDS = 1024
) (
    output [31:0] Data,
    input  [63:0] Address
);

    // Park value: `B .` (branch-to-self). Used as the architectural
    // halt sentinel by every regression test, and as the safe default
    // for any un-programmed words.
    localparam [31:0] NOP_HALT = 32'h14000000;

    // Instruction word array (public for $readmemh from testbench).
    reg [31:0] mem [0:MEM_DEPTH_WORDS-1];

    integer i;
    initial begin
        for (i = 0; i < MEM_DEPTH_WORDS; i = i + 1) mem[i] = NOP_HALT;
    end

    // PC is byte-addressed; index by PC >> 2 and mask to depth bits.
    wire [63:0] word_idx = Address >> 2;
    assign Data = mem[word_idx[$clog2(MEM_DEPTH_WORDS)-1:0]];

endmodule
