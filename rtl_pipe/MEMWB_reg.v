`timescale 1ns / 1ps
// =====================================================================
//  MEMWB_reg  --  MEM/WB pipeline register
// ---------------------------------------------------------------------
//  Last pipeline register. Its outputs are the architectural commit
//  point: anything visible at MEM/WB *is* what the program just did.
//  Coverage, SVA, and the testbench's halt-detection all read here.
// =====================================================================
module MEMWB_reg (
    input              CLK,
    input              resetl,
    // ---- MEM-stage payload ----
    input  [63:0]      in_aluout,
    input  [63:0]      in_mem_data,
    input  [4:0]       in_rd,
    input              in_mem2reg,
    input              in_regwrite,
    input  [31:0]      in_instruction,
    input  [63:0]      in_pc,
    // ---- Registered outputs ----
    output reg [63:0]  out_aluout,
    output reg [63:0]  out_mem_data,
    output reg [4:0]   out_rd,
    output reg         out_mem2reg,
    output reg         out_regwrite,
    output reg [31:0]  out_instruction,
    output reg [63:0]  out_pc
);

    initial begin
        out_aluout = 64'h0; out_mem_data = 64'h0; out_rd = 5'd0;
        out_mem2reg = 1'b0; out_regwrite = 1'b0;
        out_instruction = 32'hD503201F;
        out_pc = 64'h0;
    end

    always @(posedge CLK or negedge resetl) begin
        if (!resetl) begin
            out_aluout      <= 64'h0;
            out_mem_data    <= 64'h0;
            out_rd          <= 5'd0;
            out_mem2reg     <= 1'b0;
            out_regwrite    <= 1'b0;
            out_instruction <= 32'hD503201F;
            out_pc          <= 64'h0;
        end else begin
            out_aluout      <= in_aluout;
            out_mem_data    <= in_mem_data;
            out_rd          <= in_rd;
            out_mem2reg     <= in_mem2reg;
            out_regwrite    <= in_regwrite;
            out_instruction <= in_instruction;
            out_pc          <= in_pc;
        end
    end

endmodule
