`timescale 1ns / 1ps
// =====================================================================
//  EXMEM_reg  --  EX/MEM pipeline register
// ---------------------------------------------------------------------
//  Latches the EX-stage result, the forwarded store data, the branch
//  decision + target, and the WB-bound control signals.
//
//  `branch_taken` is the AND of the original branch enables with the
//  ALU's zero flag (for CBZ) or `1` (for unconditional B). The flush
//  controller (in the top) feeds this back to clear IF/ID and ID/EX
//  in time for the correct PC to flow through next cycle.
// =====================================================================
module EXMEM_reg (
    input              CLK,
    input              resetl,
    // ---- EX-stage payload ----
    input  [63:0]      in_aluout,
    input  [63:0]      in_rs2_data,         // store data (post-fwd in Sprint B+)
    input  [4:0]       in_rd,
    input              in_branch_taken,
    input  [63:0]      in_branch_target,
    input              in_memread,
    input              in_memwrite,
    input              in_mem2reg,
    input              in_regwrite,
    input  [31:0]      in_instruction,
    input  [63:0]      in_pc,               // commit-stage tracking
    // ---- Registered outputs ----
    output reg [63:0]  out_aluout,
    output reg [63:0]  out_rs2_data,
    output reg [4:0]   out_rd,
    output reg         out_branch_taken,
    output reg [63:0]  out_branch_target,
    output reg         out_memread,
    output reg         out_memwrite,
    output reg         out_mem2reg,
    output reg         out_regwrite,
    output reg [31:0]  out_instruction,
    output reg [63:0]  out_pc
);

    initial begin
        out_aluout = 64'h0; out_rs2_data = 64'h0; out_rd = 5'd0;
        out_branch_taken = 1'b0; out_branch_target = 64'h0;
        out_memread = 1'b0; out_memwrite = 1'b0;
        out_mem2reg = 1'b0; out_regwrite = 1'b0;
        out_instruction = 32'hD503201F;
        out_pc = 64'h0;
    end

    always @(posedge CLK or negedge resetl) begin
        if (!resetl) begin
            out_aluout        <= 64'h0;
            out_rs2_data      <= 64'h0;
            out_rd            <= 5'd0;
            out_branch_taken  <= 1'b0;
            out_branch_target <= 64'h0;
            out_memread       <= 1'b0;
            out_memwrite      <= 1'b0;
            out_mem2reg       <= 1'b0;
            out_regwrite      <= 1'b0;
            out_instruction   <= 32'hD503201F;
            out_pc            <= 64'h0;
        end else begin
            out_aluout        <= in_aluout;
            out_rs2_data      <= in_rs2_data;
            out_rd            <= in_rd;
            out_branch_taken  <= in_branch_taken;
            out_branch_target <= in_branch_target;
            out_memread       <= in_memread;
            out_memwrite      <= in_memwrite;
            out_mem2reg       <= in_mem2reg;
            out_regwrite      <= in_regwrite;
            out_instruction   <= in_instruction;
            out_pc            <= in_pc;
        end
    end

endmodule
