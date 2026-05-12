`timescale 1ns / 1ps
// =====================================================================
//  PipelinedProc_tb  --  Self-checking testbench for the 5-stage CPU
// ---------------------------------------------------------------------
//  Mirror of `SingleCycleProc_tb.sv`, retargeted at `pipelinedcpu`.
//  Reuses every scoreboard verbatim (they check ARCHITECTURAL state
//  through hierarchical references to `uut.rf.registers[]` and
//  `uut.dmem.memBank[]` — same names in both DUTs).
//
//  Differences from the single-cycle TB:
//    * Halt detection at the MEM/WB stage (commit point) instead of
//      one-cycle-ahead at IF. The testbench waits until the halt
//      opcode `0x14000000` appears at `uut.memwb.out_instruction`,
//      then drains the pipeline for a few more cycles to let any
//      in-flight non-halt instructions finish writing back.
//    * `pc_visited[]` is sampled from the WB-stage PC, so flushed
//      (speculatively fetched but never committed) PCs do NOT
//      appear in the bitmap. This is the only place where the
//      pipeline's microarchitectural reality leaks into the
//      architectural check, and it leaks in the correct direction.
//    * Sprint A: no SVA / coverage hookup yet. Those land in
//      Sprint D when the pipeline-specific assertions exist.
// =====================================================================
`define HALF_PERIOD 60
`define PERIOD      (`HALF_PERIOD * 2)
`define HALT_INSTR  32'h14000000

module PipelinedProc_tb;

    reg          CLK;
    reg          Reset_L;
    reg  [63:0]  startPC;

    wire [63:0]  MemtoRegOut;
    wire [63:0]  currentPC;

    pipelinedcpu uut (
        .CLK         (CLK),
        .resetl      (Reset_L),
        .startpc     (startPC),
        .currentpc   (currentPC),
        .MemtoRegOut (MemtoRegOut)
    );

    // ------------------------------------------------------------------
    //  Clock + watchdog
    // ------------------------------------------------------------------
    initial CLK = 1'b0;
    always  #`HALF_PERIOD CLK = ~CLK;

    integer cycle_count;
    integer cycle_timeout;
    initial begin
        cycle_count   = 0;
        cycle_timeout = 100_000;
        void'($value$plusargs("timeout=%d", cycle_timeout));
    end
    always @(posedge CLK) cycle_count = cycle_count + 1;

    // ------------------------------------------------------------------
    //  Scoreboard state
    // ------------------------------------------------------------------
    string  test_name;
    integer checks_run;
    integer checks_pass;
    integer checks_fail;
    integer verbose;

    // PC-visited bitmap, sampled at WB stage (commit point). Bubbles
    // and flushed slots have `memwb_instruction == HALT_INSTR` and
    // `memwb_pc == 0`, so they don't mark anything outside PC 0 — and
    // PC 0 marking happens for the real first instruction anyway, so
    // there's no ambiguity in practice.
    reg [1023:0] pc_visited;
    always @(posedge CLK) begin
        if (Reset_L && uut.memwb_instruction !== `HALT_INSTR)
            pc_visited[uut.memwb_pc[11:2]] <= 1'b1;
    end

    task automatic section(input string title);
        $display("[SECT] %s", title);
    endtask

    task automatic check_reg(input int idx, input [63:0] expected, input string label);
        logic [63:0] actual;
        actual = uut.rf.registers[idx];
        checks_run = checks_run + 1;
        if (actual === expected) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] X%0d (%s) = 0x%016h", idx, label, actual);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] X%0d (%s): got 0x%016h, expected 0x%016h",
                     idx, label, actual, expected);
        end
    endtask

    function automatic [63:0] dmem_word(input int unsigned addr);
        dmem_word = {uut.dmem.memBank[addr    ], uut.dmem.memBank[addr + 1],
                     uut.dmem.memBank[addr + 2], uut.dmem.memBank[addr + 3],
                     uut.dmem.memBank[addr + 4], uut.dmem.memBank[addr + 5],
                     uut.dmem.memBank[addr + 6], uut.dmem.memBank[addr + 7]};
    endfunction

    task automatic check_mem(input int unsigned addr, input [63:0] expected,
                              input string label);
        logic [63:0] actual;
        actual = dmem_word(addr);
        checks_run = checks_run + 1;
        if (actual === expected) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] MEM[0x%02h] (%s) = 0x%016h", addr, label, actual);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] MEM[0x%02h] (%s): got 0x%016h, expected 0x%016h",
                     addr, label, actual, expected);
        end
    endtask

    // Snapshot of MemtoRegOut taken when the LAST real (non-halt)
    // instruction was at the WB stage. After halt commits, this
    // preserves the "final result" reading the single-cycle TB
    // produces — same scoreboard interface, different microarchitecture.
    reg [63:0] pre_halt_memtoreg;

    task automatic check_memtoreg(input [63:0] expected, input string label);
        checks_run = checks_run + 1;
        if (pre_halt_memtoreg === expected) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] MemtoRegOut@last-commit (%s) = 0x%016h",
                     label, pre_halt_memtoreg);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] MemtoRegOut@last-commit (%s): got 0x%016h, expected 0x%016h",
                     label, pre_halt_memtoreg, expected);
        end
    endtask

    // Final-PC check: in the pipelined model, "PC at halt" is the PC
    // of the halt sentinel itself, recovered from MEM/WB so it's the
    // committed value (not the speculative fetch PC).
    reg [63:0] halt_pc;

    task automatic check_pc_at_halt(input [63:0] expected, input string label);
        checks_run = checks_run + 1;
        if (halt_pc === expected) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] PC@halt (%s) = 0x%08h", label, halt_pc[31:0]);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] PC@halt (%s): got 0x%08h, expected 0x%08h",
                     label, halt_pc[31:0], expected[31:0]);
        end
    endtask

    task automatic check_pc_visited(input [63:0] addr, input string label);
        logic bit_val;
        bit_val = pc_visited[addr[11:2]];
        checks_run = checks_run + 1;
        if (bit_val === 1'b1) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] PC 0x%08h visited (%s)", addr[31:0], label);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] PC 0x%08h NOT visited (%s)", addr[31:0], label);
        end
    endtask

    task automatic check_pc_not_visited(input [63:0] addr, input string label);
        logic bit_val;
        bit_val = pc_visited[addr[11:2]];
        checks_run = checks_run + 1;
        if (bit_val === 1'b0) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] PC 0x%08h NOT visited (%s)", addr[31:0], label);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] PC 0x%08h was visited (%s) -- dead code committed",
                     addr[31:0], label);
        end
    endtask

    // ------------------------------------------------------------------
    //  Scoreboards (copy-paste from SingleCycleProc_tb.sv — they only
    //  reach into uut.rf.registers / uut.dmem.memBank / wrapper tasks,
    //  all of which are stable across DUTs).
    // ------------------------------------------------------------------
    task automatic scoreboard_program1;
        check_reg( 9, 64'h0000_0000_0000_0001, "loop step");
        check_reg(10, 64'h0000_0000_0000_000F, "mask 0x5 | 0xA");
        check_reg(11, 64'h0000_0000_0000_0005, "mask half");
        check_reg(12, 64'h0000_0000_0000_0000, "counter remainder");
        check_reg(13, 64'h0000_0000_0000_000F, "loop iterations / reloaded");
        check_mem(64'h20, 64'h0000_0000_0000_000F, "stored counter");
        check_memtoreg(64'h0000_0000_0000_000F, "final LDUR result");
    endtask

    task automatic scoreboard_program2;
        check_reg( 9, 64'h1234_5678_9abc_def0, "combined halves");
        check_reg(10, 64'h1234_5678_9abc_def0, "reloaded from MEM[0x28]");
        check_reg(11, 64'h0000_0000_0000_0000, "X9 - X9 == 0");
        check_mem(64'h28, 64'h1234_5678_9abc_def0, "STUR target");
        check_mem(64'h30, 64'h1234_5678_0000_0000, "DMEM half hi (unchanged)");
        check_mem(64'h38, 64'h0000_0000_9abc_def0, "DMEM half lo (unchanged)");
        check_memtoreg(64'h1234_5678_9abc_def0, "final LDUR result");
    endtask

    task automatic scoreboard_program3;
        check_reg( 1, 64'hFF00_FF00_FF00_FF00, "X1 source");
        check_reg( 2, 64'h00FF_00FF_00FF_00FF, "X2 source");
        check_reg( 3, 64'hFFFF_FFFF_FFFF_FFFF, "X3 = X1 ^ X2 (EOR)");
        check_reg( 4, 64'hFF00_FF00_FF01_0000, "X4 = X1 + 0x100 (ADDI)");
        check_reg( 5, 64'hFF00_FF00_FF00_FF00, "X5 = X4 - 0x100 (SUBI, == X1)");
        check_reg( 6, 64'hFFFF_FFFF_FFFF_FFFF, "X6 reloaded from MEM[0x10]");
        check_mem(64'h10, 64'hFFFF_FFFF_FFFF_FFFF, "STUR(X3) target");
        check_memtoreg(64'hFFFF_FFFF_FFFF_FFFF, "final LDUR result");
    endtask

    task automatic scoreboard_program4;
        check_reg( 1, 64'hFFFF_FFFF_FFFF_FFFF, "X1 source");
        check_reg( 2, 64'h0000_0000_0000_0004, "X2 shift amount");
        check_reg( 3, 64'hFFFF_FFFF_FFFF_FFF0, "X3 = X1 << 4");
        check_reg( 4, 64'h0FFF_FFFF_FFFF_FFFF, "X4 = X1 >> 4");
        check_memtoreg(64'h0FFF_FFFF_FFFF_FFFF, "final LSRV result on MemtoReg path");
    endtask

    task automatic scoreboard_program5;
        check_reg( 1, 64'hDEAD_BEEF_CAFE_BABE, "X1 pattern (initial LDUR)");
        check_reg( 2, 64'hDEAD_BEEF_CAFE_BABE, "X2 pattern (initial LDUR)");
        check_reg( 3, 64'hDEAD_BEEF_CAFE_BABE, "X3 reload after NOPs+CMP");
        check_reg( 4, 64'h0, "X4 untouched");
        check_reg( 5, 64'h0, "X5 untouched");
        check_reg( 6, 64'h0, "X6 untouched");
        check_reg(31, 64'h0, "XZR storage (post-SUBS, X1==X2)");
        check_memtoreg(64'hDEAD_BEEF_CAFE_BABE, "final LDUR result");
    endtask

    task automatic scoreboard_arith;
        section("Register file (R-type and I-type ALU)");
        check_reg( 1, 64'hF0F0_F0F0_F0F0_F0F0, "X1 source (low-nibble zero)");
        check_reg( 2, 64'h0F0F_0F0F_0F0F_0F0F, "X2 source (low-nibble F)");
        check_reg( 3, 64'h0000_0000_0000_0004, "X3 shift amount");
        check_reg( 4, 64'hFFFF_FFFF_FFFF_FFFF, "X4 = X1 + X2 (ADD)");
        check_reg( 5, 64'hE1E1_E1E1_E1E1_E1E1, "X5 = X1 - X2 (SUB)");
        check_reg( 6, 64'h0000_0000_0000_0000, "X6 = X1 & X2 (AND)");
        check_reg( 7, 64'hFFFF_FFFF_FFFF_FFFF, "X7 = X1 | X2 (ORR)");
        check_reg( 8, 64'hFFFF_FFFF_FFFF_FFFF, "X8 = X1 ^ X2 (EOR)");
        check_reg( 9, 64'hF0F0_F0F0_F0F0_F100, "X9 = X1 + 0x10 (ADDI)");
        check_reg(10, 64'hF0F0_F0F0_F0F0_F0EF, "X10 = X1 - 1 (SUBI)");
        check_reg(11, 64'h0F0F_0F0F_0F0F_0F00, "X11 = X1 << 4 (LSLV)");
        check_reg(12, 64'h0F0F_0F0F_0F0F_0F0F, "X12 = X1 >> 4 (LSRV)");
        section("PC flow (straight-line, no branches)");
        check_pc_at_halt(64'h30, "halt PC after 12 sequential ops");
    endtask

    task automatic scoreboard_memory;
        section("Initial-load registers");
        check_reg( 1, 64'hDEAD_BEEF_CAFE_BABE, "X1 = MEM[0x00]");
        check_reg( 2, 64'h1234_5678_9ABC_DEF0, "X2 = MEM[0x08]");
        section("Round-trip (STUR @0x18/0x20 then LDUR back)");
        check_reg( 3, 64'hDEAD_BEEF_CAFE_BABE, "X3 = MEM[0x18] (== X1)");
        check_reg( 4, 64'h1234_5678_9ABC_DEF0, "X4 = MEM[0x20] (pre-overwrite, == X2)");
        section("Base-register + negative-offset LDUR");
        check_reg( 5, 64'h0000_0000_0000_0020, "X5 = base pointer 0x20");
        check_reg( 6, 64'hDEAD_BEEF_CAFE_BABE, "X6 = MEM[X5 - 8] = MEM[0x18]");
        section("Overwrite + reload");
        check_reg( 7, 64'h0000_0000_0000_0020, "X7 = MEM[0x20] after STUR(X5)");
        section("Final memory state");
        check_mem(64'h18, 64'hDEAD_BEEF_CAFE_BABE, "MEM[0x18] = stored X1");
        check_mem(64'h20, 64'h0000_0000_0000_0020, "MEM[0x20] = overwrite (X5)");
        check_mem(64'h00, 64'hDEAD_BEEF_CAFE_BABE, "MEM[0x00] untouched");
        check_mem(64'h08, 64'h1234_5678_9ABC_DEF0, "MEM[0x08] untouched");
    endtask

    task automatic scoreboard_branch;
        section("Loop counter (CBZ taken on exit, B backward in body)");
        check_reg( 1, 64'h0, "X1 counter decremented to 0");
        check_reg( 9, 64'h1, "X9 step unchanged");
        check_reg( 3, 64'h3, "X3 accumulator = 3 (3 loop iterations)");
        section("CBZ not-taken + B forward over dead code");
        check_reg( 4, 64'h42, "X4 = 0x42 from the CBZ-untaken path");
        section("PC flow");
        check_pc_visited    (64'h0C, "loop entry");
        check_pc_visited    (64'h10, "loop body 1st instr");
        check_pc_visited    (64'h18, "loop B-backward source");
        check_pc_visited    (64'h1C, "CBZ X3 (not taken)");
        check_pc_visited    (64'h20, "ADDI X4 = 0x42");
        check_pc_visited    (64'h24, "B +2 source");
        check_pc_not_visited(64'h28, "dead code: skipped by B +2");
        check_pc_at_halt    (64'h2C, "halt PC after forward-B");
    endtask

    task automatic scoreboard_immediate;
        section("MOVZ -- single-shift loads at every hw position");
        check_reg( 1, 64'h0000_0000_0000_1234, "MOVZ #0x1234, LSL #0");
        check_reg( 2, 64'h0000_0000_5678_0000, "MOVZ #0x5678, LSL #16");
        check_reg( 3, 64'h0000_ABCD_0000_0000, "MOVZ #0xABCD, LSL #32");
        check_reg( 4, 64'hFFFF_0000_0000_0000, "MOVZ #0xFFFF, LSL #48");
        section("ADDI / SUBI on a MOVZ-loaded register");
        check_reg( 5, 64'h0000_0000_0000_1334, "X5 = X1 + 0x100 (ADDI)");
        check_reg( 6, 64'h0000_0000_0000_1233, "X6 = X1 - 1     (SUBI)");
        section("Composing a 64-bit constant: MOVZ ladder + ORRs");
        check_reg( 7, 64'h0000_0000_5678_1234, "X7 = X1 | X2  (low half)");
        check_reg( 8, 64'hFFFF_ABCD_0000_0000, "X8 = X3 | X4  (high half)");
        check_reg( 9, 64'hFFFF_ABCD_5678_1234, "X9 = full 64-bit constant");
        check_memtoreg(64'hFFFF_ABCD_5678_1234, "final ORR result");
    endtask

    task automatic scoreboard_edge_xzr;
        section("XZR read-as-zero through both regfile read ports");
        check_reg( 1, 64'h1234_5678_9ABC_DEF0, "X1 source pattern (sanity)");
        check_reg( 2, 64'hFFFF_FFFF_FFFF_FFFF, "X2 source pattern (sanity)");
        check_reg( 3, 64'h0,                  "ADD  X3 = XZR + XZR  (both ports)");
        check_reg( 4, 64'h1234_5678_9ABC_DEF0, "ADD  X4 = XZR + X1   (port A == 0)");
        check_reg( 5, 64'h1234_5678_9ABC_DEF0, "ADD  X5 = X1  + XZR  (port B == 0)");
        check_reg( 6, 64'h1234_5678_9ABC_DEF0, "SUB  X6 = X1  - XZR  (port B == 0)");
        check_reg( 7, 64'h0,                  "AND  X7 = X1  & XZR  (logic zero)");
        check_reg( 8, 64'hFFFF_FFFF_FFFF_FFFF, "ORR  X8 = XZR | X2   (port A == 0)");
        section("Stored-XZR round-trip (STUR XZR + LDUR back)");
        check_reg( 9, 64'h0,                  "X9 = MEM[0x10] after STUR XZR");
        check_mem(64'h10, 64'h0,              "MEM[0x10] = 0 (XZR read was zero)");
    endtask

    task automatic scoreboard_cov_regs;
        section("Destination-register coverage (ADDI Xn, XZR, #n)");
        check_reg( 0, 64'h0000_0000_0000_0000, "X0  = 0x000");
        check_reg(14, 64'h0000_0000_0000_000E, "X14 = 0x00E");
        check_reg(15, 64'h0000_0000_0000_000F, "X15 = 0x00F");
        check_reg(16, 64'h0000_0000_0000_0010, "X16 = 0x010");
        check_reg(17, 64'h0000_0000_0000_0011, "X17 = 0x011");
        check_reg(18, 64'h0000_0000_0000_0012, "X18 = 0x012");
        check_reg(19, 64'h0000_0000_0000_0013, "X19 = 0x013");
        check_reg(20, 64'h0000_0000_0000_0014, "X20 = 0x014");
        check_reg(21, 64'h0000_0000_0000_0015, "X21 = 0x015");
        check_reg(22, 64'h0000_0000_0000_0016, "X22 = 0x016");
        check_reg(23, 64'h0000_0000_0000_0017, "X23 = 0x017");
        check_reg(24, 64'h0000_0000_0000_0018, "X24 = 0x018");
        check_reg(25, 64'h0000_0000_0000_0019, "X25 = 0x019");
        check_reg(26, 64'h0000_0000_0000_001A, "X26 = 0x01A");
        check_reg(27, 64'h0000_0000_0000_001B, "X27 = 0x01B");
        check_reg(28, 64'h0000_0000_0000_001C, "X28 = 0x01C");
        check_reg(29, 64'h0000_0000_0000_001D, "X29 = 0x01D");
        check_reg(30, 64'h0000_0000_0000_001E, "X30 = 0x01E");
    endtask

    task automatic scoreboard_edge_chain;
        section("Back-to-back dependent ALU chain");
        check_reg( 1, 64'd1,                  "X1 = 1                       (seed)");
        check_reg( 2, 64'd3,                  "X2 = X1 + 2");
        check_reg( 3, 64'd6,                  "X3 = X2 + 3");
        check_reg( 4, 64'd10,                 "X4 = X3 + 4");
        check_reg( 5, 64'd15,                 "X5 = X4 + 5");
        check_reg( 6, 64'd5,                  "X6 = X5 - X4");
        check_reg( 7, 64'hFFFF_FFFF_FFFF_FFFF,"X7 = X6 - X3 = -1 (wrap)");
        check_reg( 8, 64'd2,                  "X8 = X7 + X2 (sum across the wrap)");
        check_reg( 9, 64'd3,                  "X9 = X8 + X1");
        check_reg(10, 64'd6,                  "X10 = X9 + X9 (same-reg, both ports)");
    endtask

    task automatic scoreboard_edge_imm;
        section("imm12 base pointer + LDUR with imm9 boundaries");
        check_reg( 2, 64'h0000_0000_0000_0200, "X2 = 0x200 (ADDI imm12 mid-range)");
        check_reg( 3, 64'h3333_3333_3333_3333, "X3 = MEM[0x200]   (imm9 =    0)");
        check_reg( 4, 64'h4444_4444_4444_4444, "X4 = MEM[0x2F8]   (imm9 = +248, near-max +)");
        check_reg( 5, 64'h1111_1111_1111_1111, "X5 = MEM[0x100]   (imm9 = -256, min negative)");
        check_reg( 6, 64'h2222_2222_2222_2222, "X6 = MEM[0x108]   (imm9 = -248)");
        section("imm12 boundary on ADDI / SUBI");
        check_reg( 7, 64'h0000_0000_0000_07FF, "X7 = ADDI #0x7FF  (max safe imm12)");
        check_reg( 8, 64'hFFFF_FFFF_FFFF_FFFF, "X8 = SUBI XZR, #1 = -1 (all-ones via wrap)");
        check_reg( 9, 64'h0000_0000_0000_0800, "X9 = X7 + 1       (boundary crossing)");
    endtask

    // ------------------------------------------------------------------
    //  Test orchestration
    // ------------------------------------------------------------------
    string imem_path;
    string dmem_path;
    string vcd_path;
    integer halt_seen;
    integer drain_cycles;

    initial begin
        if (!$value$plusargs("vcd=%s", vcd_path)) vcd_path = "results/sim_pipe.vcd";
        $dumpfile(vcd_path);
        $dumpvars(0, PipelinedProc_tb);

        if (!$value$plusargs("test=%s", test_name)) test_name = "program1";
        if (!$value$plusargs("verbose=%d", verbose)) verbose = 0;

        imem_path = $sformatf("tb/tests/%s.imem.hex", test_name);
        dmem_path = $sformatf("tb/tests/%s.dmem.hex", test_name);

        $display("==========================================================");
        $display(" Test: %s  (pipelined DUT)", test_name);
        $display("==========================================================");
        $display("[INFO] IMEM = %s", imem_path);
        $display("[INFO] DMEM = %s", dmem_path);

        checks_run        = 0;
        checks_pass       = 0;
        checks_fail       = 0;
        halt_seen         = 0;
        pre_halt_memtoreg = 64'h0;
        halt_pc           = 64'h0;
        pc_visited        = 1024'h0;

        Reset_L = 1'b0;
        startPC = 64'h0;
        @(posedge CLK); @(negedge CLK);
        @(posedge CLK); @(negedge CLK);

        $readmemh(imem_path, uut.imem.mem);
        $readmemh(dmem_path, uut.dmem.memBank);
        for (int i = 0; i < 32; i = i + 1) uut.rf.registers[i] = 64'h0;

        @(posedge CLK); @(negedge CLK);
        #1 Reset_L = 1'b1;

        // Halt detection: the halt sentinel commits when it reaches the
        // WB stage (i.e., is present at `uut.memwb_instruction`). Until
        // then, snapshot the WB-stage MemtoRegOut every cycle a real
        // (non-halt, non-bubble) instruction commits — the last such
        // snapshot is what `check_memtoreg(...)` consumes.
        drain_cycles = 0;
        while (!halt_seen && cycle_count < cycle_timeout) begin
            @(posedge CLK);
            @(negedge CLK);

            if (verbose) begin
                $display("    cyc=%0d  IF.pc=0x%h IF/ID=0x%h ID/EX=0x%h EX/MEM=0x%h MEM/WB=0x%h",
                         cycle_count, currentPC,
                         uut.ifid_instruction, uut.idex_instruction,
                         uut.exmem_instruction, uut.memwb_instruction);
            end

            // Snapshot MemtoRegOut from the previous committed instr
            // (the one currently at WB) BEFORE the halt reaches WB.
            if (uut.memwb_instruction !== `HALT_INSTR
                && uut.memwb_regwrite === 1'b1) begin
                pre_halt_memtoreg = MemtoRegOut;
            end

            // Halt reached at MEM/WB stage: record PC of halt, then
            // drain a few more cycles so any earlier in-flight
            // instructions can reach regfile / DMEM.
            if (uut.memwb_instruction === `HALT_INSTR
                && uut.memwb_pc !== 64'h0) begin
                halt_pc   = uut.memwb_pc;
                halt_seen = 1;
            end
        end

        if (!halt_seen) begin
            $display("[FAIL] %s: watchdog expired after %0d cycles (no halt sentinel reached)",
                     test_name, cycle_count);
            $display("RESULT: %s FAILED", test_name);
            $finish;
        end

        // Drain: let any in-flight non-halt instructions finish writing
        // back. 4 cycles is sufficient given halt was caught at WB and
        // the deepest in-flight slot is MEM/WB itself.
        for (int d = 0; d < 4; d = d + 1) begin
            @(posedge CLK); @(negedge CLK);
            if (uut.memwb_instruction !== `HALT_INSTR
                && uut.memwb_regwrite === 1'b1) begin
                pre_halt_memtoreg = MemtoRegOut;
            end
        end

        #10;

        $display("[INFO] Halt reached after %0d cycles (halt PC = 0x%08h)",
                 cycle_count, halt_pc[31:0]);

        if      (test_name == "program1")    scoreboard_program1();
        else if (test_name == "program2")    scoreboard_program2();
        else if (test_name == "program3")    scoreboard_program3();
        else if (test_name == "program4")    scoreboard_program4();
        else if (test_name == "program5")    scoreboard_program5();
        else if (test_name == "arith")       scoreboard_arith();
        else if (test_name == "memory")      scoreboard_memory();
        else if (test_name == "branch")      scoreboard_branch();
        else if (test_name == "immediate")   scoreboard_immediate();
        else if (test_name == "edge_xzr")    scoreboard_edge_xzr();
        else if (test_name == "edge_chain")  scoreboard_edge_chain();
        else if (test_name == "edge_imm")    scoreboard_edge_imm();
        else if (test_name == "cov_regs")    scoreboard_cov_regs();
        else begin
            $display("[FAIL] %s: unknown test (no scoreboard defined)", test_name);
            checks_fail = checks_fail + 1;
        end

        $display("----------------------------------------------------------");
        if (checks_fail == 0 && checks_run > 0) begin
            $display("RESULT: %s PASSED (%0d/%0d checks)",
                     test_name, checks_pass, checks_run);
        end else begin
            $display("RESULT: %s FAILED (%0d/%0d checks passed, %0d failed)",
                     test_name, checks_pass, checks_run, checks_fail);
        end
        $display("==========================================================");
        $finish;
    end

endmodule
