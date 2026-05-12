`timescale 1ns / 1ps
// =====================================================================
//  singlecycle  --  Top-level single-cycle ARMv8-style CPU
// ---------------------------------------------------------------------
//  Wires together the seven core blocks (control, regfile, ALU,
//  sign-extender, IMEM, DMEM, next-PC logic) and the three datapath
//  muxes (ALUSrc, MemtoReg, Reg2loc) to execute one ARMv8-style
//  instruction per clock cycle.
//
//  Inputs
//    CLK            System clock.
//    resetl         ACTIVE-LOW synchronous reset. While 0, the PC is
//                   forced to `startpc` on each negedge.
//    startpc [63:0] PC value loaded while `resetl == 0`. The
//                   `RESET_PC` parameter provides a default for
//                   simulations that wire this constant.
//
//  Outputs
//    currentpc   [63:0]   Architectural PC. Updates on negedge CLK.
//    MemtoRegOut [63:0]   Final writeback-data signal (the value
//                         heading into the register file's BusW
//                         port). Useful as a one-signal probe of
//                         "what just happened this cycle".
//
//  Internal register-address mapping (note the naming quirk)
//  ----------------------------------------------------------
//    The local wires `rm` and `rn` predate this refactor and DO NOT
//    match ARMv8 mnemonics directly:
//
//        Local `rm` (= instr[ 9: 5])  ↔  ARMv8 Rn  ↔  RegisterFile RA → BusA
//        Local `rn` (mux of instr fields) ↔ ARMv8 Rm or Rt  ↔  RB → BusB
//        Local `rd` (= instr[ 4: 0])  ↔  ARMv8 Rd / Rt       ↔  RW
//
//    The ALU always computes BusA <op> BusB, which lines up with the
//    ARMv8 semantics (`Rd = Rn op Rm`). Local names are kept for
//    minimal-diff stability with the original lab solution.
//
//  Parameters
//    RESET_PC          Default `startpc` value (caller may still
//                      override at runtime; the input wins). 0 by
//                      default to match the existing testbench.
//    IMEM_DEPTH_WORDS  Forwarded to InstructionMemory.
//    DMEM_DEPTH_BYTES  Forwarded to DataMemory.
// =====================================================================
module singlecycle #(
    parameter [63:0]   RESET_PC          = 64'h0,
    parameter integer  IMEM_DEPTH_WORDS  = 1024,
    parameter integer  DMEM_DEPTH_BYTES  = 1024
) (
    input             resetl,
    input  [63:0]     startpc,
    output reg [63:0] currentpc,
    output [63:0]     MemtoRegOut,
    input             CLK
);

    // ---- Next-PC fabric ---------------------------------------------
    wire [63:0] nextpc;
    wire [31:0] instruction;

    // ---- Instruction-field splits -----------------------------------
    // See header note: these wire names trail behind ARMv8 nomenclature.
    wire [ 4:0] rd      = instruction[ 4: 0];
    wire [ 4:0] rm      = instruction[ 9: 5];
    wire [ 4:0] rn;                                // muxed below
    wire [10:0] opcode  = instruction[31:21];
    wire [ 5:0] op2     = instruction[15:10];      // 2-source sub-decode
    wire [25:0] seInput = instruction[25: 0];

    // ---- Control fan-out --------------------------------------------
    wire        reg2loc;
    wire        alusrc;
    wire        mem2reg;
    wire        regwrite;
    wire        memread;
    wire        memwrite;
    wire        branch;
    wire        uncond_branch;
    wire [3:0]  aluctrl;
    wire [2:0]  signop;

    // ---- Register-file ports ----------------------------------------
    wire [63:0] regoutA;       // BusA
    wire [63:0] regoutB;       // BusB

    // ---- ALU / sign-extender / memory -------------------------------
    wire [63:0] alusrc_out;    // ALU B-input after the ALUSrc mux
    wire [63:0] aluout;
    wire        zero;
    wire [63:0] extimm;
    wire [63:0] readData;

    // ---- PC update (synchronous, negedge-aligned) -------------------
    //  resetl=0  -> load startpc (parameter RESET_PC by default).
    //  resetl=1  -> commit the combinational nextpc.
    always @(negedge CLK) begin
        if (resetl) currentpc <= #3 nextpc;
        else        currentpc <= #3 startpc;
    end

    // ---- Datapath muxes (Reg2loc, ALUSrc, MemtoReg) -----------------
    assign rn          = reg2loc ? instruction[ 4: 0] : instruction[20:16];
    assign alusrc_out  = alusrc  ? extimm             : regoutB;
    assign MemtoRegOut = mem2reg ? readData           : aluout;

    // ---- Block instances --------------------------------------------
    InstructionMemory #(
        .MEM_DEPTH_WORDS(IMEM_DEPTH_WORDS)
    ) imem (
        .Data    (instruction),
        .Address (currentpc)
    );

    control ctrl (
        .reg2loc       (reg2loc),
        .alusrc        (alusrc),
        .mem2reg       (mem2reg),
        .regwrite      (regwrite),
        .memread       (memread),
        .memwrite      (memwrite),
        .branch        (branch),
        .uncond_branch (uncond_branch),
        .aluop         (aluctrl),
        .signop        (signop),
        .opcode        (opcode),
        .op2           (op2)
    );

    ALU alu (
        .BusW    (aluout),
        .BusA    (regoutA),
        .BusB    (alusrc_out),
        .ALUCtrl (aluctrl),
        .Zero    (zero)
    );

    SignExtender se (
        .BusImm (extimm),
        .Input  (seInput),
        .Ctrl   (signop)
    );

    NextPClogic pclogic (
        .CurrentPC    (currentpc),
        .SignExtImm64 (extimm),
        .Branch       (branch),
        .ALUZero      (zero),
        .Uncondbranch (uncond_branch),
        .NextPC       (nextpc)
    );

    RegisterFile rf (
        .RegWr (regwrite),
        .RA    (rm),
        .RB    (rn),
        .RW    (rd),
        .BusW  (MemtoRegOut),
        .BusA  (regoutA),
        .BusB  (regoutB),
        .Clk   (CLK)
    );

    DataMemory #(
        .MEM_DEPTH_BYTES(DMEM_DEPTH_BYTES)
    ) dmem (
        .Address     (aluout),
        .WriteData   (regoutB),
        .ReadData    (readData),
        .MemoryWrite (memwrite),
        .MemoryRead  (memread),
        .Clock       (CLK)
    );

    // Mark RESET_PC as used for synthesis tools / lint cleanliness:
    // the parameter is currently informational (the existing TB
    // drives `startpc` directly); tying it into an unused output
    // would change the module interface. Suppress the warning.
    /* verilator lint_off UNUSED */
    wire [63:0] _unused_reset_pc = RESET_PC;
    /* verilator lint_on UNUSED */

endmodule
