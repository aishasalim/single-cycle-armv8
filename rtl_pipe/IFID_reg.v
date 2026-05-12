`timescale 1ns / 1ps
// =====================================================================
//  IFID_reg  --  IF/ID pipeline register
// ---------------------------------------------------------------------
//  Latches the fetch-stage payload at posedge CLK and presents it to
//  the ID stage. Bubble representation: `instruction = NOP` (HINT #0,
//  encoded 0xD503201F) which the control decoder maps to all-zero
//  control signals (regwrite = memwrite = branch = uncond_branch = 0).
//
//  NOTE: it is critical that the bubble does NOT decode to a branch.
//  Choosing `B .` (0x14000000) as the bubble — superficially attractive
//  because IMEM uses the same opcode as its un-programmed default —
//  causes a self-perpetuating flush loop: every bubble in IF/ID
//  propagates `unc_b = 1` into ID/EX, which the EX stage reads as
//  "branch taken", which flushes IF/ID into another bubble, ad
//  infinitum. (Found the hard way during Sprint A bring-up; see
//  docs/BUG_LOG.md entry #10.)
//
//  Inputs
//    CLK, resetl       Async-low reset (matches single-cycle convention).
//    stall             Hold current contents (PC also frozen elsewhere
//                      on this same signal). Set on a load-use hazard
//                      starting Sprint C.
//    flush             Replace contents with a bubble at next posedge.
//                      Set on branch-taken to drop the speculative
//                      fetch.
//    in_instruction    32-bit instruction word from IMEM.
//    in_pc / in_pc_p4  PC of *this* instruction, and PC+4.
//
//  Outputs (registered)
//    out_instruction, out_pc, out_pc_p4
// =====================================================================
`define BUBBLE_INSTR  32'hD503201F   // NOP (HINT #0) — decodes to all-zero control

module IFID_reg (
    input              CLK,
    input              resetl,
    input              stall,
    input              flush,
    input  [31:0]      in_instruction,
    input  [63:0]      in_pc,
    input  [63:0]      in_pc_p4,
    output reg [31:0]  out_instruction,
    output reg [63:0]  out_pc,
    output reg [63:0]  out_pc_p4
);

    initial begin
        out_instruction = `BUBBLE_INSTR;
        out_pc          = 64'h0;
        out_pc_p4       = 64'h0;
    end

    // Stall has priority over flush: stall freezes IF/ID by definition
    // (we want the same instruction to re-enter ID after the bubble it
    // inserted into ID/EX cycles through). Then flush replaces with a
    // bubble. Otherwise latch normally.
    always @(posedge CLK or negedge resetl) begin
        if (!resetl) begin
            out_instruction <= `BUBBLE_INSTR;
            out_pc          <= 64'h0;
            out_pc_p4       <= 64'h0;
        end else if (stall) begin
            // hold
        end else if (flush) begin
            out_instruction <= `BUBBLE_INSTR;
            out_pc          <= 64'h0;
            out_pc_p4       <= 64'h0;
        end else begin
            out_instruction <= in_instruction;
            out_pc          <= in_pc;
            out_pc_p4       <= in_pc_p4;
        end
    end

endmodule
