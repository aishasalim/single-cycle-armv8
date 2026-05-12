`timescale 1ns / 1ps
// =====================================================================
//  cpu_cov  --  Lightweight functional coverage collector for `singlecycle`
// ---------------------------------------------------------------------
//  Sibling-instantiated next to `cpu_sva` in the testbench, wired with
//  hierarchical references to DUT signals (same approach as cpu_sva,
//  for the same iverilog-12 `bind`-parsing reason). Samples once per
//  posedge CLK after reset is released.
//
//  Bin groups
//  ----------
//    OP   Opcode class    15 bins: every supported mnemonic + "OTHER"
//    ALU  ALU op          8 bins:  AND / OR / XOR / ADD / SUB / PASSB / LSL / LSR
//    SE   Sign-ext mode   6 bins:  SE_I / SE_D / SE_B / SE_CB / SE_MOVZ / SE_NONE
//    BR   Branch outcome  4 bins:  B taken / CBZ taken / CBZ not taken / no-branch
//    MEM  Memory access   3 bins:  load / store / neither
//    WB   Writeback path  3 bins:  ALU result / MEM result / no-write
//    DST  Destination reg 32 bins: per X0..X31 write
//
//  Each cycle, the collector charges exactly one bin in OP / ALU / SE /
//  BR / MEM / WB and (when regwrite=1) one bin in DST. The total cycle
//  count is exposed as `cov_cycles`, so the testbench can print
//  per-test coverage and `tools/coverage_summary.py` can aggregate.
//
//  Why bare counters instead of `covergroup` / `coverpoint`?
//    iverilog 12 does not implement SystemVerilog covergroups. This
//    file gives the equivalent functional-coverage view in 200 lines
//    of vanilla SV that every simulator we care about will parse.
// =====================================================================

`define ALU_AND   4'b0000
`define ALU_OR    4'b0001
`define ALU_ADD   4'b0010
`define ALU_SUB   4'b0110
`define ALU_PASSB 4'b0111
`define ALU_XOR   4'b1000
`define ALU_LSL   4'b1001
`define ALU_LSR   4'b1010

`define SE_I      3'b000
`define SE_D      3'b001
`define SE_B      3'b010
`define SE_CB     3'b011
`define SE_MOVZ   3'b100
`define SE_NONE   3'b111

// Opcode-class indices (used as array indices in cov_op[]).
`define OPC_LDUR    0
`define OPC_STUR    1
`define OPC_ADDREG  2
`define OPC_SUBREG  3
`define OPC_ANDREG  4
`define OPC_ORRREG  5
`define OPC_EORREG  6
`define OPC_LSLV    7
`define OPC_LSRV    8
`define OPC_ADDI    9
`define OPC_SUBI   10
`define OPC_B      11
`define OPC_CBZ    12
`define OPC_MOVZ   13
`define OPC_NOP    14
`define OPC_OTHER  15
`define OPC_N      16

module cpu_cov (
    input             CLK,
    input             resetl,
    input     [31:0]  instruction,
    input     [ 3:0]  aluctrl,
    input     [ 2:0]  signop,
    input             branch,
    input             uncond_branch,
    input             zero,
    input             regwrite,
    input             memread,
    input             memwrite,
    input             mem2reg,
    input     [ 4:0]  rd
);

    // ------------------------------------------------------------------
    //  Counters (all integers so iverilog handles printf-style %0d cleanly)
    // ------------------------------------------------------------------
    integer cov_cycles;

    integer cov_op  [0:`OPC_N-1];      // 16 opcode-class buckets
    integer cov_alu [0:15];            // ALUCtrl value -> count
    integer cov_se  [0:7];             // SignOp  value -> count

    integer cov_b_uncond;              // B  (always taken)
    integer cov_cbz_taken;             // CBZ where zero==1
    integer cov_cbz_not_taken;         // CBZ where zero==0
    integer cov_no_branch;             // neither control bit set

    integer cov_load;                  // memread
    integer cov_store;                 // memwrite
    integer cov_mem_neither;           // !memread & !memwrite

    integer cov_wb_alu;                // regwrite=1, mem2reg=0
    integer cov_wb_mem;                // regwrite=1, mem2reg=1
    integer cov_wb_none;               // regwrite=0

    integer cov_dst [0:31];            // Rd write counts (only when regwrite=1)

    // ------------------------------------------------------------------
    //  Reset every counter at simulation start. The testbench launches
    //  a fresh simulator process per test, so this re-runs naturally.
    // ------------------------------------------------------------------
    integer i;
    initial begin
        cov_cycles        = 0;
        cov_b_uncond      = 0;
        cov_cbz_taken     = 0;
        cov_cbz_not_taken = 0;
        cov_no_branch     = 0;
        cov_load          = 0;
        cov_store         = 0;
        cov_mem_neither   = 0;
        cov_wb_alu        = 0;
        cov_wb_mem        = 0;
        cov_wb_none       = 0;
        for (i = 0; i < `OPC_N; i = i + 1) cov_op [i] = 0;
        for (i = 0; i < 16;     i = i + 1) cov_alu[i] = 0;
        for (i = 0; i < 8;      i = i + 1) cov_se [i] = 0;
        for (i = 0; i < 32;     i = i + 1) cov_dst[i] = 0;
    end

    // ------------------------------------------------------------------
    //  Opcode classifier — mirrors rtl/SingleCycleControl.v's casez set
    //  exactly. The two are paired by construction; a divergence here
    //  would show up as a coverage-bin "no hit on a supported opcode"
    //  in the regression's [COV] dump.
    // ------------------------------------------------------------------
    function automatic integer classify_opcode;
        input [31:0] instr;
        reg     [10:0] opc;
        reg     [ 5:0] op2;
        begin
            opc = instr[31:21];
            op2 = instr[15:10];
            casez (opc)
                11'b??111000010: classify_opcode = `OPC_LDUR;
                11'b??111000000: classify_opcode = `OPC_STUR;
                11'b?0001010???: classify_opcode = `OPC_ANDREG;
                11'b?0101010???: classify_opcode = `OPC_ORRREG;
                11'b?1001010???: classify_opcode = `OPC_EORREG;
                11'b?0?01011???: classify_opcode = `OPC_ADDREG;
                11'b?1?01011???: classify_opcode = `OPC_SUBREG;
                11'b?0011010110: classify_opcode = (op2 == 6'b001000) ? `OPC_LSLV :
                                                   (op2 == 6'b001001) ? `OPC_LSRV :
                                                                        `OPC_OTHER;
                11'b?0?10001???: classify_opcode = `OPC_ADDI;
                11'b?1?10001???: classify_opcode = `OPC_SUBI;
                11'b?00101?????: classify_opcode = `OPC_B;
                11'b?011010????: classify_opcode = `OPC_CBZ;
                11'b?10100101??: classify_opcode = `OPC_MOVZ;
                11'b11010101000: classify_opcode = `OPC_NOP;
                default:         classify_opcode = `OPC_OTHER;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------
    //  Sample on posedge CLK while reset is de-asserted. Exactly one
    //  bin is incremented per category per cycle (so cycle-count and
    //  per-category totals stay in sync).
    // ------------------------------------------------------------------
    integer op_idx;
    always @(posedge CLK) begin
        if (resetl) begin
            cov_cycles = cov_cycles + 1;

            // ---- Opcode bucket ----------------------------------------
            op_idx = classify_opcode(instruction);
            cov_op[op_idx] = cov_op[op_idx] + 1;

            // ---- ALU op bucket ----------------------------------------
            // Some bins (e.g. 4'b0011, 4'b0100…) are never legal; if
            // they ever fire it's a real control-decoder bug and the
            // SVA layer's A5 (ALUCtrl !X) will fire first.
            if (^aluctrl !== 1'bx)
                cov_alu[aluctrl] = cov_alu[aluctrl] + 1;

            // ---- SignOp bucket ----------------------------------------
            if (^signop !== 1'bx)
                cov_se[signop] = cov_se[signop] + 1;

            // ---- Branch outcome --------------------------------------
            if (uncond_branch === 1'b1)
                cov_b_uncond = cov_b_uncond + 1;
            else if (branch === 1'b1 && zero === 1'b1)
                cov_cbz_taken = cov_cbz_taken + 1;
            else if (branch === 1'b1 && zero === 1'b0)
                cov_cbz_not_taken = cov_cbz_not_taken + 1;
            else
                cov_no_branch = cov_no_branch + 1;

            // ---- Memory access ---------------------------------------
            if (memread === 1'b1)       cov_load        = cov_load + 1;
            else if (memwrite === 1'b1) cov_store       = cov_store + 1;
            else                        cov_mem_neither = cov_mem_neither + 1;

            // ---- Writeback path --------------------------------------
            if (regwrite === 1'b0)      cov_wb_none = cov_wb_none + 1;
            else if (mem2reg === 1'b1)  cov_wb_mem  = cov_wb_mem  + 1;
            else                        cov_wb_alu  = cov_wb_alu  + 1;

            // ---- Destination register --------------------------------
            // Only credit Rd when an actual write would land. X31 is
            // *included* in DST coverage on purpose: it lets the SVA
            // A8/A9 contract ("X31 reads as zero") line up with a
            // visible "yes, writes targeting X31 did happen, and were
            // architecturally invisible" coverage data point.
            if (regwrite === 1'b1 && (^rd !== 1'bx))
                cov_dst[rd] = cov_dst[rd] + 1;
        end
    end

    // ------------------------------------------------------------------
    //  Helper invoked from the testbench at end-of-test to dump a
    //  machine-parseable [COV] block. Format is stable: tokens are
    //  space-separated, every category prefixed by `cov.<group>.<bin>`,
    //  so `tools/coverage_summary.py` can scrape with a flat regex
    //  rather than parse markdown tables.
    // ------------------------------------------------------------------
    task automatic dump_coverage(input string test_name);
        integer j;
        begin
            $display("[COV] === %s (cycles=%0d) ===", test_name, cov_cycles);

            // Opcode
            $display("[COV] cov.op.LDUR=%0d",   cov_op[`OPC_LDUR  ]);
            $display("[COV] cov.op.STUR=%0d",   cov_op[`OPC_STUR  ]);
            $display("[COV] cov.op.ADDREG=%0d", cov_op[`OPC_ADDREG]);
            $display("[COV] cov.op.SUBREG=%0d", cov_op[`OPC_SUBREG]);
            $display("[COV] cov.op.ANDREG=%0d", cov_op[`OPC_ANDREG]);
            $display("[COV] cov.op.ORRREG=%0d", cov_op[`OPC_ORRREG]);
            $display("[COV] cov.op.EORREG=%0d", cov_op[`OPC_EORREG]);
            $display("[COV] cov.op.LSLV=%0d",   cov_op[`OPC_LSLV  ]);
            $display("[COV] cov.op.LSRV=%0d",   cov_op[`OPC_LSRV  ]);
            $display("[COV] cov.op.ADDI=%0d",   cov_op[`OPC_ADDI  ]);
            $display("[COV] cov.op.SUBI=%0d",   cov_op[`OPC_SUBI  ]);
            $display("[COV] cov.op.B=%0d",      cov_op[`OPC_B     ]);
            $display("[COV] cov.op.CBZ=%0d",    cov_op[`OPC_CBZ   ]);
            $display("[COV] cov.op.MOVZ=%0d",   cov_op[`OPC_MOVZ  ]);
            $display("[COV] cov.op.NOP=%0d",    cov_op[`OPC_NOP   ]);
            $display("[COV] cov.op.OTHER=%0d",  cov_op[`OPC_OTHER ]);

            // ALU op
            $display("[COV] cov.alu.AND=%0d",   cov_alu[`ALU_AND  ]);
            $display("[COV] cov.alu.OR=%0d",    cov_alu[`ALU_OR   ]);
            $display("[COV] cov.alu.XOR=%0d",   cov_alu[`ALU_XOR  ]);
            $display("[COV] cov.alu.ADD=%0d",   cov_alu[`ALU_ADD  ]);
            $display("[COV] cov.alu.SUB=%0d",   cov_alu[`ALU_SUB  ]);
            $display("[COV] cov.alu.PASSB=%0d", cov_alu[`ALU_PASSB]);
            $display("[COV] cov.alu.LSL=%0d",   cov_alu[`ALU_LSL  ]);
            $display("[COV] cov.alu.LSR=%0d",   cov_alu[`ALU_LSR  ]);

            // Sign-ext mode
            $display("[COV] cov.se.SE_I=%0d",    cov_se[`SE_I   ]);
            $display("[COV] cov.se.SE_D=%0d",    cov_se[`SE_D   ]);
            $display("[COV] cov.se.SE_B=%0d",    cov_se[`SE_B   ]);
            $display("[COV] cov.se.SE_CB=%0d",   cov_se[`SE_CB  ]);
            $display("[COV] cov.se.SE_MOVZ=%0d", cov_se[`SE_MOVZ]);
            $display("[COV] cov.se.SE_NONE=%0d", cov_se[`SE_NONE]);

            // Branch outcome
            $display("[COV] cov.br.B_TAKEN=%0d",       cov_b_uncond);
            $display("[COV] cov.br.CBZ_TAKEN=%0d",     cov_cbz_taken);
            $display("[COV] cov.br.CBZ_NOT_TAKEN=%0d", cov_cbz_not_taken);
            $display("[COV] cov.br.NO_BRANCH=%0d",     cov_no_branch);

            // Memory
            $display("[COV] cov.mem.LOAD=%0d",    cov_load);
            $display("[COV] cov.mem.STORE=%0d",   cov_store);
            $display("[COV] cov.mem.NEITHER=%0d", cov_mem_neither);

            // Writeback
            $display("[COV] cov.wb.FROM_ALU=%0d",  cov_wb_alu);
            $display("[COV] cov.wb.FROM_MEM=%0d",  cov_wb_mem);
            $display("[COV] cov.wb.NO_WRITE=%0d",  cov_wb_none);

            // Destination registers — emit every bin so the aggregator
            // doesn't have to guess which were exercised.
            for (j = 0; j < 32; j = j + 1)
                $display("[COV] cov.dst.X%0d=%0d", j, cov_dst[j]);

            $display("[COV] === end ===");
        end
    endtask

endmodule
