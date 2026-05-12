`timescale 1ns / 1ps
// =====================================================================
//  pipelinedcpu  --  5-stage pipelined ARMv8-style processor (Sprint A)
// ---------------------------------------------------------------------
//  Same external interface as `singlecycle` so the testbench can swap
//  DUTs and reuse most scoreboards. Splits the single-cycle datapath
//  into IF / ID / EX / MEM / WB with one pipeline register between
//  each pair of stages. Reuses the existing blocks unchanged:
//      InstructionMemory  (IF)
//      control + SignExtender + RegisterFile  (ID)
//      ALU  (EX)
//      DataMemory  (MEM)
//
//  Sprint A scope
//  --------------
//  Implemented in this file:
//    * Pipeline registers IF/ID, ID/EX, EX/MEM, MEM/WB.
//    * PC update at posedge: sequential PC+4 by default, branch_target
//      override on EX-resolved taken branches.
//    * Branch flush of IF/ID and ID/EX on taken branches (without it
//      the halt sentinel `B .` would also let the two speculatively
//      fetched slots commit, corrupting architectural state).
//
//  NOT yet implemented:
//    * Forwarding (back-to-back RAW dependencies will read stale
//      values; tests that depend on them fail until Sprint B).
//    * Load-use hazard stalling (one cycle of latency between LDUR
//      and a dependent consumer; tests with LDUR-then-immediate-use
//      fail until Sprint C).
//
//  Timing model
//  ------------
//    * All four pipeline registers latch at posedge CLK.
//    * PC also updates at posedge CLK.
//    * RegisterFile writes at negedge CLK (existing semantics): a WB
//      that latches at posedge N writes the regfile at negedge N, so
//      an ID that latches at posedge N+1 reads the post-write value.
//      → 3-cycle-apart producer/consumer pairs naturally work without
//        forwarding (via this same-cycle WB-before-ID-latch bypass);
//        1- and 2-cycle pairs need the forwarding unit (Sprint B).
//    * Branch resolves in EX (uses ALU's `Zero`). Two-cycle flush
//      penalty per taken branch.
// =====================================================================

// Bubble representation is defined in IFID_reg.v (NOP, 0xD503201F).
// We intentionally avoid `B .` here — it would decode to an
// unconditional branch and self-perpetuate the flush state.

module pipelinedcpu #(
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

    // ==================================================================
    //  Sprint A: no hazard / forwarding glue yet. Tie the placeholders
    //  to 0 so the pipeline registers see no stall and no extra flush.
    //  Branch-taken flush is the only flush wire used in this sprint.
    // ==================================================================
    wire pc_stall   = 1'b0;          // (Sprint C) load-use stall
    wire ifid_stall = 1'b0;          // (Sprint C) load-use stall

    // -----------------------------------------------------------------
    //  IF stage
    // -----------------------------------------------------------------
    wire [63:0] if_pc       = currentpc;
    wire [63:0] if_pc_plus4 = currentpc + 64'h4;
    wire [31:0] if_instruction;

    InstructionMemory #(.MEM_DEPTH_WORDS(IMEM_DEPTH_WORDS)) imem (
        .Data    (if_instruction),
        .Address (if_pc)
    );

    // -----------------------------------------------------------------
    //  IF/ID pipeline register
    // -----------------------------------------------------------------
    wire flush_ifid;             // assigned below from EX-stage branch decision
    wire [31:0] ifid_instruction;
    wire [63:0] ifid_pc;
    wire [63:0] ifid_pc_plus4;

    IFID_reg ifid (
        .CLK             (CLK),
        .resetl          (resetl),
        .stall           (ifid_stall),
        .flush           (flush_ifid),
        .in_instruction  (if_instruction),
        .in_pc           (if_pc),
        .in_pc_p4        (if_pc_plus4),
        .out_instruction (ifid_instruction),
        .out_pc          (ifid_pc),
        .out_pc_p4       (ifid_pc_plus4)
    );

    // -----------------------------------------------------------------
    //  ID stage — control decode, sign extension, register-file reads
    // -----------------------------------------------------------------
    wire [10:0] id_opcode = ifid_instruction[31:21];
    wire [ 5:0] id_op2    = ifid_instruction[15:10];
    wire [ 4:0] id_rs1    = ifid_instruction[ 9: 5];   // BusA select (== single-cycle's `rm`)
    wire [ 4:0] id_rd     = ifid_instruction[ 4: 0];
    wire [25:0] id_seInput= ifid_instruction[25: 0];

    wire        id_reg2loc, id_alusrc, id_mem2reg, id_regwrite;
    wire        id_memread, id_memwrite, id_branch, id_unc_b;
    wire [3:0]  id_aluctrl;
    wire [2:0]  id_signop;

    control ctrl (
        .reg2loc       (id_reg2loc),
        .alusrc        (id_alusrc),
        .mem2reg       (id_mem2reg),
        .regwrite      (id_regwrite),
        .memread       (id_memread),
        .memwrite      (id_memwrite),
        .branch        (id_branch),
        .uncond_branch (id_unc_b),
        .aluop         (id_aluctrl),
        .signop        (id_signop),
        .opcode        (id_opcode),
        .op2           (id_op2)
    );

    // BusB-side register selector follows the existing convention:
    // reg2loc=1 → instr[4:0] (Rt for STUR/CBZ), else instr[20:16] (Rm).
    wire [4:0] id_rs2 = id_reg2loc ? ifid_instruction[4:0]
                                    : ifid_instruction[20:16];

    wire [63:0] id_rs1_data;
    wire [63:0] id_rs2_data;
    wire [63:0] id_extimm;

    SignExtender se (
        .BusImm (id_extimm),
        .Input  (id_seInput),
        .Ctrl   (id_signop)
    );

    // RegisterFile is shared with WB stage below; declare WB wires here
    // so we can wire them into the regfile.
    wire        wb_regwrite;
    wire [4:0]  wb_rd;
    wire [63:0] wb_value;

    RegisterFile rf (
        .RegWr (wb_regwrite),
        .RA    (id_rs1),
        .RB    (id_rs2),
        .RW    (wb_rd),
        .BusW  (wb_value),
        .BusA  (id_rs1_data),
        .BusB  (id_rs2_data),
        .Clk   (CLK)
    );

    // -----------------------------------------------------------------
    //  ID/EX pipeline register
    // -----------------------------------------------------------------
    wire flush_idex;
    wire [4:0]  idex_rs1, idex_rs2, idex_rd;
    wire [63:0] idex_rs1_data, idex_rs2_data, idex_extimm;
    wire [63:0] idex_pc, idex_pc_plus4;
    wire [3:0]  idex_aluctrl;
    wire        idex_alusrc, idex_branch, idex_unc_b;
    wire        idex_memread, idex_memwrite, idex_mem2reg, idex_regwrite;
    wire [2:0]  idex_signop;
    wire [31:0] idex_instruction;

    IDEX_reg idex (
        .CLK             (CLK),
        .resetl          (resetl),
        .flush           (flush_idex),
        .in_rs1          (id_rs1),
        .in_rs2          (id_rs2),
        .in_rd           (id_rd),
        .in_rs1_data     (id_rs1_data),
        .in_rs2_data     (id_rs2_data),
        .in_extimm       (id_extimm),
        .in_pc           (ifid_pc),
        .in_pc_p4        (ifid_pc_plus4),
        .in_aluctrl      (id_aluctrl),
        .in_alusrc       (id_alusrc),
        .in_branch       (id_branch),
        .in_unc_b        (id_unc_b),
        .in_memread      (id_memread),
        .in_memwrite     (id_memwrite),
        .in_mem2reg      (id_mem2reg),
        .in_regwrite     (id_regwrite),
        .in_signop       (id_signop),
        .in_instruction  (ifid_instruction),
        .out_rs1         (idex_rs1),
        .out_rs2         (idex_rs2),
        .out_rd          (idex_rd),
        .out_rs1_data    (idex_rs1_data),
        .out_rs2_data    (idex_rs2_data),
        .out_extimm      (idex_extimm),
        .out_pc          (idex_pc),
        .out_pc_p4       (idex_pc_plus4),
        .out_aluctrl     (idex_aluctrl),
        .out_alusrc      (idex_alusrc),
        .out_branch      (idex_branch),
        .out_unc_b       (idex_unc_b),
        .out_memread     (idex_memread),
        .out_memwrite    (idex_memwrite),
        .out_mem2reg     (idex_mem2reg),
        .out_regwrite    (idex_regwrite),
        .out_signop      (idex_signop),
        .out_instruction (idex_instruction)
    );

    // -----------------------------------------------------------------
    //  EX stage — ALU + branch resolution
    // -----------------------------------------------------------------
    // Sprint A: no forwarding. EX inputs are exactly the ID/EX read
    // values. Forwarding muxes will be inserted here in Sprint B.
    wire [63:0] ex_alu_a = idex_rs1_data;
    wire [63:0] ex_alu_b_pre_fwd = idex_rs2_data;
    wire [63:0] ex_alu_b = idex_alusrc ? idex_extimm : ex_alu_b_pre_fwd;

    wire [63:0] ex_aluout;
    wire        ex_zero;

    ALU alu (
        .BusW    (ex_aluout),
        .BusA    (ex_alu_a),
        .BusB    (ex_alu_b),
        .ALUCtrl (idex_aluctrl),
        .Zero    (ex_zero)
    );

    // Branch decision: matches the single-cycle NextPClogic combo.
    // unc_b → always taken; branch (CBZ) → taken when ALU result zero.
    wire ex_branch_taken = idex_unc_b || (idex_branch && ex_zero);
    // Branch target = PC of the branch + (extimm << 2). Same shift
    // semantics as rtl/NextPClogic.v.
    wire [63:0] ex_branch_target = idex_pc + (idex_extimm << 2);

    // Flush wires used above. A taken branch invalidates the two
    // already-speculatively-fetched instructions sitting in IF/ID and
    // ID/EX (after this cycle's posedge, ID/EX would otherwise pick
    // up IF/ID's contents — flushing IDEX_reg blocks that).
    assign flush_ifid = ex_branch_taken;
    assign flush_idex = ex_branch_taken;

    // -----------------------------------------------------------------
    //  EX/MEM pipeline register
    // -----------------------------------------------------------------
    wire [63:0] exmem_aluout;
    wire [63:0] exmem_rs2_data;
    wire [4:0]  exmem_rd;
    wire        exmem_branch_taken;
    wire [63:0] exmem_branch_target;
    wire        exmem_memread, exmem_memwrite, exmem_mem2reg, exmem_regwrite;
    wire [31:0] exmem_instruction;
    wire [63:0] exmem_pc;

    EXMEM_reg exmem (
        .CLK              (CLK),
        .resetl           (resetl),
        .in_aluout        (ex_aluout),
        .in_rs2_data      (ex_alu_b_pre_fwd),  // store data, pre-mux
        .in_rd            (idex_rd),
        .in_branch_taken  (ex_branch_taken),
        .in_branch_target (ex_branch_target),
        .in_memread       (idex_memread),
        .in_memwrite      (idex_memwrite),
        .in_mem2reg       (idex_mem2reg),
        .in_regwrite      (idex_regwrite),
        .in_instruction   (idex_instruction),
        .in_pc            (idex_pc),
        .out_aluout       (exmem_aluout),
        .out_rs2_data     (exmem_rs2_data),
        .out_rd           (exmem_rd),
        .out_branch_taken (exmem_branch_taken),
        .out_branch_target(exmem_branch_target),
        .out_memread      (exmem_memread),
        .out_memwrite     (exmem_memwrite),
        .out_mem2reg      (exmem_mem2reg),
        .out_regwrite     (exmem_regwrite),
        .out_instruction  (exmem_instruction),
        .out_pc           (exmem_pc)
    );

    // -----------------------------------------------------------------
    //  MEM stage — DataMemory access
    // -----------------------------------------------------------------
    wire [63:0] mem_read_data;

    DataMemory #(.MEM_DEPTH_BYTES(DMEM_DEPTH_BYTES)) dmem (
        .Address     (exmem_aluout),
        .WriteData   (exmem_rs2_data),
        .ReadData    (mem_read_data),
        .MemoryWrite (exmem_memwrite),
        .MemoryRead  (exmem_memread),
        .Clock       (CLK)
    );

    // -----------------------------------------------------------------
    //  MEM/WB pipeline register
    // -----------------------------------------------------------------
    wire [63:0] memwb_aluout;
    wire [63:0] memwb_mem_data;
    wire [4:0]  memwb_rd;
    wire        memwb_mem2reg, memwb_regwrite;
    wire [31:0] memwb_instruction;
    wire [63:0] memwb_pc;

    MEMWB_reg memwb (
        .CLK            (CLK),
        .resetl         (resetl),
        .in_aluout      (exmem_aluout),
        .in_mem_data    (mem_read_data),
        .in_rd          (exmem_rd),
        .in_mem2reg     (exmem_mem2reg),
        .in_regwrite    (exmem_regwrite),
        .in_instruction (exmem_instruction),
        .in_pc          (exmem_pc),
        .out_aluout     (memwb_aluout),
        .out_mem_data   (memwb_mem_data),
        .out_rd         (memwb_rd),
        .out_mem2reg    (memwb_mem2reg),
        .out_regwrite   (memwb_regwrite),
        .out_instruction(memwb_instruction),
        .out_pc         (memwb_pc)
    );

    // -----------------------------------------------------------------
    //  WB stage — writeback mux, regfile write port driven from here
    // -----------------------------------------------------------------
    assign wb_value    = memwb_mem2reg ? memwb_mem_data : memwb_aluout;
    assign wb_regwrite = memwb_regwrite;
    assign wb_rd       = memwb_rd;

    // External MemtoRegOut probe = WB-stage writeback value. This
    // matches the *architectural commit* value (one cycle ago in
    // single-cycle terms), which is what `check_memtoreg(...)`
    // wants to see for the final result.
    assign MemtoRegOut = wb_value;

    // -----------------------------------------------------------------
    //  PC update
    // -----------------------------------------------------------------
    //  Posedge update keeps PC in lockstep with the pipeline registers.
    //  Async reset matches the existing testbench's reset sequence.
    // -----------------------------------------------------------------
    always @(posedge CLK or negedge resetl) begin
        if (!resetl)
            currentpc <= startpc;
        else if (ex_branch_taken)
            currentpc <= ex_branch_target;
        else if (pc_stall)
            currentpc <= currentpc;          // hold (Sprint C)
        else
            currentpc <= currentpc + 64'h4;
    end

    // Mark parameters as touched for lint cleanliness (mirrors the
    // single-cycle top's pattern).
    /* verilator lint_off UNUSED */
    wire [63:0] _unused_reset_pc = RESET_PC;
    /* verilator lint_on UNUSED */

endmodule
