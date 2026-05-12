`timescale 1ns / 1ps
// =====================================================================
//  IDEX_reg  --  ID/EX pipeline register
// ---------------------------------------------------------------------
//  Latches the decode-stage payload: register read values, immediate,
//  control signals for EX / MEM / WB, register addresses for the
//  forwarding unit, and a pass-through copy of the instruction word
//  so commit-stage coverage / SVA can re-classify the opcode.
//
//  Bubble = all control bits driven to 0 (regwrite=memwrite=branch=
//  uncond_branch=0 → no architectural effect). The "valid" concept is
//  encoded implicitly in those zeros, matching the single-cycle
//  control-decoder safe-default convention.
//
//  Inputs
//    in_rs1 / in_rs2 / in_rd   5-bit register addresses (rs1=rm, rs2=rn).
//    in_rs1_data / in_rs2_data Register-file read ports.
//    in_extimm                 Sign-extended immediate.
//    in_pc / in_pc_p4          PC of this instruction; PC+4.
//    in_aluctrl                Decoded ALU op.
//    in_alusrc                 EX-stage mux select.
//    in_branch, in_unc_b       Branch enables (consumed at EX).
//    in_memread, in_memwrite, in_mem2reg, in_regwrite   M/WB controls.
//    in_signop                 Diagnostic only (helps SVA assert
//                              extimm-shape correctness).
//    in_instruction            For coverage classification at commit.
//    flush                     Replace with a bubble at next posedge.
// =====================================================================
module IDEX_reg (
    input              CLK,
    input              resetl,
    input              flush,
    // ---- ID-stage payload ----
    input  [4:0]       in_rs1,
    input  [4:0]       in_rs2,
    input  [4:0]       in_rd,
    input  [63:0]      in_rs1_data,
    input  [63:0]      in_rs2_data,
    input  [63:0]      in_extimm,
    input  [63:0]      in_pc,
    input  [63:0]      in_pc_p4,
    input  [3:0]       in_aluctrl,
    input              in_alusrc,
    input              in_branch,
    input              in_unc_b,
    input              in_memread,
    input              in_memwrite,
    input              in_mem2reg,
    input              in_regwrite,
    input  [2:0]       in_signop,
    input  [31:0]      in_instruction,
    // ---- Registered outputs ----
    output reg [4:0]   out_rs1,
    output reg [4:0]   out_rs2,
    output reg [4:0]   out_rd,
    output reg [63:0]  out_rs1_data,
    output reg [63:0]  out_rs2_data,
    output reg [63:0]  out_extimm,
    output reg [63:0]  out_pc,
    output reg [63:0]  out_pc_p4,
    output reg [3:0]   out_aluctrl,
    output reg         out_alusrc,
    output reg         out_branch,
    output reg         out_unc_b,
    output reg         out_memread,
    output reg         out_memwrite,
    output reg         out_mem2reg,
    output reg         out_regwrite,
    output reg [2:0]   out_signop,
    output reg [31:0]  out_instruction
);

    initial begin
        out_rs1 = 5'd0; out_rs2 = 5'd0; out_rd = 5'd0;
        out_rs1_data = 64'h0; out_rs2_data = 64'h0; out_extimm = 64'h0;
        out_pc = 64'h0; out_pc_p4 = 64'h0;
        out_aluctrl = 4'b0; out_alusrc = 1'b0;
        out_branch = 1'b0; out_unc_b = 1'b0;
        out_memread = 1'b0; out_memwrite = 1'b0;
        out_mem2reg = 1'b0; out_regwrite = 1'b0;
        out_signop = 3'b111; out_instruction = 32'hD503201F;
    end

    always @(posedge CLK or negedge resetl) begin
        if (!resetl || flush) begin
            // Bubble: clear every control bit; preserve nothing.
            out_rs1       <= 5'd0;
            out_rs2       <= 5'd0;
            out_rd        <= 5'd0;
            out_rs1_data  <= 64'h0;
            out_rs2_data  <= 64'h0;
            out_extimm    <= 64'h0;
            out_pc        <= 64'h0;
            out_pc_p4     <= 64'h0;
            out_aluctrl   <= 4'b0;
            out_alusrc    <= 1'b0;
            out_branch    <= 1'b0;
            out_unc_b     <= 1'b0;
            out_memread   <= 1'b0;
            out_memwrite  <= 1'b0;
            out_mem2reg   <= 1'b0;
            out_regwrite  <= 1'b0;
            out_signop    <= 3'b111;
            out_instruction <= 32'hD503201F;
        end else begin
            out_rs1       <= in_rs1;
            out_rs2       <= in_rs2;
            out_rd        <= in_rd;
            out_rs1_data  <= in_rs1_data;
            out_rs2_data  <= in_rs2_data;
            out_extimm    <= in_extimm;
            out_pc        <= in_pc;
            out_pc_p4     <= in_pc_p4;
            out_aluctrl   <= in_aluctrl;
            out_alusrc    <= in_alusrc;
            out_branch    <= in_branch;
            out_unc_b     <= in_unc_b;
            out_memread   <= in_memread;
            out_memwrite  <= in_memwrite;
            out_mem2reg   <= in_mem2reg;
            out_regwrite  <= in_regwrite;
            out_signop    <= in_signop;
            out_instruction <= in_instruction;
        end
    end

endmodule
