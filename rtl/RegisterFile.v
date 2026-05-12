`timescale 1ns / 1ps
// =====================================================================
//  RegisterFile
// ---------------------------------------------------------------------
//  Two-read-port, one-write-port register file. Sized for ARMv8 by
//  default (32 architectural registers, X0..X31, each 64 bits).
//
//  Inputs
//    Clk           Clock; writes commit on the falling edge.
//    RegWr         Write enable.
//    RA   [4:0]    Read-port-A address (→ BusA).
//    RB   [4:0]    Read-port-B address (→ BusB).
//    RW   [4:0]    Write-port address.
//    BusW [63:0]   Write data.
//
//  Outputs
//    BusA [63:0]   Read port A (= 0 when RA == 31, the XZR alias).
//    BusB [63:0]   Read port B (= 0 when RB == 31, the XZR alias).
//
//  Assumptions / invariants
//    * X31 (XZR) reads as zero; writes targeting X31 still LAND in
//      `registers[31]` because the write port doesn't filter on RW,
//      but the read-port mux forces the output to zero, so XZR
//      *behaves* as immutable from a software-visible perspective.
//      (A bind-time assertion in the verification plan covers this.)
//    * Read ports are asynchronous with a small #2 delay to keep
//      the single-cycle datapath ordering visible in waveforms.
//    * Write port samples on the falling edge so the ALU has the
//      full positive-edge half-cycle to produce its result before
//      writeback commits.
//    * `registers[*]` is uninitialised in this RTL — the verification
//      testbench zeroes the array post-load for deterministic tests.
//      A real implementation would have an explicit reset path.
//
//  Parameters
//    NUM_REGS    Number of architectural registers (default 32).
//                Must be a power of two and ≥ 2; `ADDR_W` is computed
//                from this.
//    DATA_W      Register width in bits (default 64). The
//                surrounding datapath assumes 64; changing this is
//                not yet plumbed through the rest of the design.
// =====================================================================
module RegisterFile #(
    parameter integer NUM_REGS = 32,
    parameter integer DATA_W   = 64
) (
    output [DATA_W-1:0] BusA,
    output [DATA_W-1:0] BusB,
    input  [DATA_W-1:0] BusW,
    input  [$clog2(NUM_REGS)-1:0] RA,
    input  [$clog2(NUM_REGS)-1:0] RB,
    input  [$clog2(NUM_REGS)-1:0] RW,
    input               RegWr,
    input               Clk
);

    localparam integer ZERO_IDX = NUM_REGS - 1;  // XZR position (X31 in ARMv8)

    reg [DATA_W-1:0] registers [0:NUM_REGS-1];

    // Asynchronous reads; XZR returns zero unconditionally.
    assign #2 BusA = (RA == ZERO_IDX) ? {DATA_W{1'b0}} : registers[RA];
    assign #2 BusB = (RB == ZERO_IDX) ? {DATA_W{1'b0}} : registers[RB];

    // Writeback on falling edge — same edge that updates PC, so all
    // architectural state moves together.
    always @(negedge Clk) begin
        if (RegWr) begin
            registers[RW] <= #3 BusW;
        end
    end

endmodule
