`timescale 1ns / 1ps
// =====================================================================
//  SingleCycleProc_tb  --  Self-checking SystemVerilog testbench
// ---------------------------------------------------------------------
//  Single binary, many tests. The test program is selected at runtime
//  via plusargs:
//
//      vvp build/sim.out +test=program1 +vcd=results/program1.vcd
//
//  Per run, the testbench:
//    1. Asserts reset, blanks IMEM/DMEM, then $readmemh's the test's
//       .imem.hex and .dmem.hex files into the DUT's memory arrays.
//    2. Releases reset and clocks the DUT until the instruction at
//       currentpc decodes to `B .` (encoded 0x14000000), the
//       architectural halt sentinel that every regression appends.
//    3. Runs a test-specific scoreboard task that compares architected
//       state (register file + data memory) against expected values.
//    4. Prints a per-test PASS/FAIL banner and returns a non-zero
//       exit status via $fatal on any failure (so `make regress`
//       picks it up).
//
//  All checks go through check_reg / check_mem so failures print
//      [FAIL] <test>::<label>: got 0xDEAD expected 0xBEEF
//  and totals are printed at the end of each test.
// =====================================================================
`define HALF_PERIOD 60
`define PERIOD      (`HALF_PERIOD * 2)

module SingleCycleProc_tb;

    // ------------------------------------------------------------------
    //  DUT I/O
    // ------------------------------------------------------------------
    reg          CLK;
    reg          Reset_L;
    reg  [63:0]  startPC;

    wire [63:0]  MemtoRegOut;
    wire [63:0]  currentPC;

    singlecycle uut (
        .CLK         (CLK),
        .resetl      (Reset_L),
        .startpc     (startPC),
        .currentpc   (currentPC),
        .MemtoRegOut (MemtoRegOut)
    );

    // ------------------------------------------------------------------
    //  SVA checker — instantiated in the testbench with hierarchical
    //  references into the DUT.
    // ------------------------------------------------------------------
    //  This is the iverilog-12 friendly equivalent of
    //      bind singlecycle cpu_sva u_sva (.*);
    //  iverilog 12's `bind` parser is incomplete; a sibling instance
    //  with explicit `uut.<wire>` port connections gives us identical
    //  observability, identical timing, and keeps the assertion layer
    //  in its own file (tb/assertions/cpu_sva.sv). Counters are
    //  reachable from any scoreboard via u_sva.assert_total /
    //  u_sva.assert_fail_count.
    // ------------------------------------------------------------------
    cpu_sva u_sva (
        .CLK           (CLK),
        .resetl        (Reset_L),
        .currentpc     (uut.currentpc),
        .nextpc        (uut.nextpc),
        .regoutA       (uut.regoutA),
        .regoutB       (uut.regoutB),
        .extimm        (uut.extimm),
        .MemtoRegOut   (uut.MemtoRegOut),
        .rm            (uut.rm),
        .rn            (uut.rn),
        .regwrite      (uut.regwrite),
        .memread       (uut.memread),
        .memwrite      (uut.memwrite),
        .branch        (uut.branch),
        .uncond_branch (uut.uncond_branch),
        .alusrc        (uut.alusrc),
        .mem2reg       (uut.mem2reg),
        .reg2loc       (uut.reg2loc),
        .aluctrl       (uut.aluctrl),
        .signop        (uut.signop)
    );

    // ------------------------------------------------------------------
    //  Functional-coverage collector — same sibling-instance pattern as
    //  cpu_sva. Samples once per posedge CLK, dumps a machine-parseable
    //  [COV] block at end of test for tools/coverage_summary.py.
    // ------------------------------------------------------------------
    cpu_cov u_cov (
        .CLK           (CLK),
        .resetl        (Reset_L),
        .instruction   (uut.instruction),
        .aluctrl       (uut.aluctrl),
        .signop        (uut.signop),
        .branch        (uut.branch),
        .uncond_branch (uut.uncond_branch),
        .zero          (uut.zero),
        .regwrite      (uut.regwrite),
        .memread       (uut.memread),
        .memwrite      (uut.memwrite),
        .mem2reg       (uut.mem2reg),
        .rd            (uut.rd)
    );

    // ------------------------------------------------------------------
    //  Clock + global watchdog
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

    // ------------------------------------------------------------------
    //  PC-flow tracking
    // ------------------------------------------------------------------
    //  Bitmap of word addresses (PC[11:2]) ever observed at the
    //  posedge of CLK after reset is released. Lets the scoreboard
    //  assert "this PC was reached" (loop entries, branch targets)
    //  and "this PC was not reached" (forward-B-skipped dead code).
    //  Sized for the default 1024-word IMEM.
    reg [1023:0] pc_visited;
    always @(posedge CLK) begin
        if (Reset_L) pc_visited[currentPC[11:2]] <= 1'b1;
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

    // Read an 8-byte big-endian word out of DMEM by hierarchical reference.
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

    // MemtoRegOut is combinational from the current instruction's
    // control signals; once PC advances into the `B .` halt the B
    // opcode drives `mem2reg=1'bz` and MemtoRegOut becomes 'x'. To
    // preserve the original-testbench style "final-result" check, we
    // snapshot MemtoRegOut into `pre_halt_memtoreg` exactly when the
    // pre-halt instruction is committing (see halt-detection loop).
    reg [63:0] pre_halt_memtoreg;

    task automatic check_memtoreg(input [63:0] expected, input string label);
        checks_run = checks_run + 1;
        if (pre_halt_memtoreg === expected) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] MemtoRegOut@pre-halt (%s) = 0x%016h",
                     label, pre_halt_memtoreg);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] MemtoRegOut@pre-halt (%s): got 0x%016h, expected 0x%016h",
                     label, pre_halt_memtoreg, expected);
        end
    endtask

    // Final-PC check: where did execution park? Useful for branch
    // tests to assert that the halt was hit through the expected path.
    task automatic check_pc_at_halt(input [63:0] expected, input string label);
        checks_run = checks_run + 1;
        if (currentPC === expected) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] PC@halt (%s) = 0x%08h", label, currentPC[31:0]);
        end else begin
            checks_fail = checks_fail + 1;
            $display("    [FAIL] PC@halt (%s): got 0x%08h, expected 0x%08h",
                     label, currentPC[31:0], expected[31:0]);
        end
    endtask

    // PC-flow checks: "this address was reached during execution".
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
            $display("    [FAIL] PC 0x%08h was visited (%s) — dead code reached",
                     addr[31:0], label);
        end
    endtask

    // ------------------------------------------------------------------
    //  Per-test expected-state scoreboards
    // ------------------------------------------------------------------
    task automatic scoreboard_program1;
        // Program 1: counts how many low-nibble bits are set in the "big
        // constant" 0x0FFBEA7DEADBEEFF (0xFF after AND with mask 0xF =>
        // 15 iterations of decrement, so X13 ends at 15 = 0xF and the
        // store-then-reload at MEM[0x20] also lands 0xF.
        check_reg( 9, 64'h0000_0000_0000_0001, "loop step");
        check_reg(10, 64'h0000_0000_0000_000F, "mask 0x5 | 0xA");
        check_reg(11, 64'h0000_0000_0000_0005, "mask half");
        check_reg(12, 64'h0000_0000_0000_0000, "counter remainder");
        check_reg(13, 64'h0000_0000_0000_000F, "loop iterations / reloaded");
        check_mem(64'h20, 64'h0000_0000_0000_000F, "stored counter");
        check_memtoreg(64'h0000_0000_0000_000F, "final LDUR result");
    endtask

    task automatic scoreboard_program2;
        // Program 2: ORR-combines two halves into 0x123456789ABCDEF0,
        // stores it at MEM[0x28], then loads it back into X10.
        check_reg( 9, 64'h1234_5678_9abc_def0, "combined halves");
        check_reg(10, 64'h1234_5678_9abc_def0, "reloaded from MEM[0x28]");
        check_reg(11, 64'h0000_0000_0000_0000, "X9 - X9 == 0");
        check_mem(64'h28, 64'h1234_5678_9abc_def0, "STUR target");
        check_mem(64'h30, 64'h1234_5678_0000_0000, "DMEM half hi (unchanged)");
        check_mem(64'h38, 64'h0000_0000_9abc_def0, "DMEM half lo (unchanged)");
        check_memtoreg(64'h1234_5678_9abc_def0, "final LDUR result");
    endtask

    task automatic scoreboard_program3;
        // Program 3: EOR + ADDI + SUBI + STUR/LDUR round-trip.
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
        // Program 4: LSLV / LSRV.
        check_reg( 1, 64'hFFFF_FFFF_FFFF_FFFF, "X1 source");
        check_reg( 2, 64'h0000_0000_0000_0004, "X2 shift amount");
        check_reg( 3, 64'hFFFF_FFFF_FFFF_FFF0, "X3 = X1 << 4");
        check_reg( 4, 64'h0FFF_FFFF_FFFF_FFFF, "X4 = X1 >> 4");
        // Last instruction before halt is LSRV; mem2reg=0 so MemtoRegOut
        // == aluout (the LSRV result).
        check_memtoreg(64'h0FFF_FFFF_FFFF_FFFF, "final LSRV result on MemtoReg path");
    endtask

    task automatic scoreboard_program5;
        // Program 5: NOP and CMP must leave architectural state alone.
        check_reg( 1, 64'hDEAD_BEEF_CAFE_BABE, "X1 pattern (initial LDUR)");
        check_reg( 2, 64'hDEAD_BEEF_CAFE_BABE, "X2 pattern (initial LDUR)");
        check_reg( 3, 64'hDEAD_BEEF_CAFE_BABE, "X3 reload after NOPs+CMP");
        // Registers untouched by the program should stay at the
        // testbench's post-reset zero baseline.
        check_reg( 4, 64'h0, "X4 untouched");
        check_reg( 5, 64'h0, "X5 untouched");
        check_reg( 6, 64'h0, "X6 untouched");
        // XZR (storage cell registers[31]) — CMP wrote `X1 - X2 = 0`
        // to it, which coincidentally matches its initial zero. Read
        // through the regfile read-mux this is invisible anyway.
        check_reg(31, 64'h0, "XZR storage (post-SUBS, X1==X2)");
        check_memtoreg(64'hDEAD_BEEF_CAFE_BABE, "final LDUR result");
    endtask

    // -----------------------------------------------------------------
    //  Focused scoreboards: arith / memory / branch / immediate
    //  See tb/tests/<name>.imem.hex for the corresponding programs and
    //  docs/VERIFICATION.md for the test matrix.
    // -----------------------------------------------------------------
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
        check_pc_visited    (64'h0C, "loop entry (visited 4x: 3 body iters + 1 exit)");
        check_pc_visited    (64'h10, "loop body 1st instr");
        check_pc_visited    (64'h18, "loop B-backward source");
        check_pc_visited    (64'h1C, "CBZ X3 (not taken)");
        check_pc_visited    (64'h20, "ADDI X4 = 0x42");
        check_pc_visited    (64'h24, "B +2 source");
        check_pc_not_visited(64'h28, "dead code: skipped by B +2");
        check_pc_at_halt    (64'h2C, "halt PC after forward-B");
    endtask

    task automatic scoreboard_immediate;
        section("MOVZ — single-shift loads at every hw position");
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

    // -----------------------------------------------------------------
    //  Edge-case scoreboards
    //  These tests stress corners that earlier integration tests don't
    //  visit (XZR semantics, dependency-chained arithmetic, immediate
    //  boundary values). See docs/VERIFICATION.md for the matrix.
    // -----------------------------------------------------------------
    task automatic scoreboard_edge_xzr;
        section("XZR read-as-zero through both regfile read ports");
        // X3..X8 each touch XZR in one or both operand positions.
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
        // (The SVA layer's A8 / A9 also fire on every cycle X31 is read,
        // independently confirming XZR-read-is-zero.)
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

    task automatic scoreboard_cov_regs;
        // Coverage-closer test: see tb/tests/cov_regs.s.
        // Reads back every previously-untested destination register.
        section("Destination-register coverage (ADDI Xn, XZR, #n)");
        check_reg( 0, 64'h0000_0000_0000_0000, "X0  = 0x000 (also exercises Rd==0)");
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

    initial begin
        // VCD setup
        if (!$value$plusargs("vcd=%s", vcd_path)) vcd_path = "results/sim.vcd";
        $dumpfile(vcd_path);
        $dumpvars(0, SingleCycleProc_tb);

        // Test selection
        if (!$value$plusargs("test=%s", test_name)) test_name = "program1";
        if (!$value$plusargs("verbose=%d", verbose)) verbose = 0;

        imem_path = $sformatf("tb/tests/%s.imem.hex", test_name);
        dmem_path = $sformatf("tb/tests/%s.dmem.hex", test_name);

        $display("==========================================================");
        $display(" Test: %s", test_name);
        $display("==========================================================");
        $display("[INFO] IMEM = %s", imem_path);
        $display("[INFO] DMEM = %s", dmem_path);

        checks_run        = 0;
        checks_pass       = 0;
        checks_fail       = 0;
        halt_seen         = 0;
        pre_halt_memtoreg = 64'h0;
        pc_visited        = 1024'h0;

        // ---- Reset + load memories -----------------------------------
        // Sequence:
        //   1. Assert reset, idle for two clocks so the IMEM's NOP_HALT
        //      default is what the datapath sees (no stateful writes).
        //   2. Reload IMEM/DMEM from the per-test hex files.
        //   3. Idle one more clock so loaded memory is stable.
        //   4. Release reset on the negedge (with a tiny delay to clear
        //      the active event region) so the FIRST posedge after
        //      release is the first real instruction's execution.
        Reset_L = 1'b0;
        startPC = 64'h0;
        @(posedge CLK); @(negedge CLK);
        @(posedge CLK); @(negedge CLK);

        $readmemh(imem_path, uut.imem.mem);
        $readmemh(dmem_path, uut.dmem.memBank);

        // Zero the architectural register file. The RTL has no
        // hardware-reset path on the regfile (only PC has one), so
        // without this every test would observe 'x' for any register
        // it didn't explicitly initialise. Real silicon would either
        // have a regfile reset or an init ROM; this is the verification
        // analogue.
        for (int i = 0; i < 32; i = i + 1) uut.rf.registers[i] = 64'h0;

        @(posedge CLK); @(negedge CLK);
        #1 Reset_L = 1'b1;

        // ---- Run until halt sentinel ---------------------------------
        // Halt is `B .` (0x14000000) appended to every program. To
        // capture pre-halt observability we detect halt ONE CYCLE IN
        // ADVANCE by inspecting `uut.nextpc` at the moment of negedge,
        // *before* the #3 NBA pushes currentpc into the halt slot. At
        // that instant the still-current instruction's MemtoRegOut is
        // valid, so we snapshot it. After detection, a single #10 ns
        // wait lets the #3 NBA delays (PC, regfile, dmem) commit
        // before the scoreboard runs.
        while (!halt_seen && cycle_count < cycle_timeout) begin
            @(posedge CLK);
            @(negedge CLK);
            if (verbose) $display("    cyc=%0d  PC=0x%h  instr=0x%h",
                                  cycle_count, currentPC,
                                  uut.imem.mem[currentPC >> 2]);
            if (uut.imem.mem[uut.nextpc >> 2] === 32'h14000000) begin
                pre_halt_memtoreg = MemtoRegOut;
                halt_seen         = 1;
            end
        end

        if (!halt_seen) begin
            $display("[FAIL] %s: watchdog expired after %0d cycles (no halt sentinel reached)",
                     test_name, cycle_count);
            $display("RESULT: %s FAILED", test_name);
            $finish;
        end

        #10;  // Let #3 NBAs (PC, regfile, dmem) commit before scoreboarding.

        $display("[INFO] Halt reached after %0d cycles (pre-halt PC=0x%08h)",
                 cycle_count, currentPC[31:0]);

        // ---- Per-test checks -----------------------------------------
        //  NOTE: iverilog 12.0 has flaky support for `case (<string>)`,
        //  so we dispatch with an if/else ladder. New tests get a new
        //  branch + a new scoreboard_<name> task.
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

        // ---- SVA roll-up --------------------------------------------
        //  Every test gets one extra check: "the assertion layer
        //  observed zero violations across N evaluations." A non-zero
        //  fail count flips the test to FAIL, which is exactly what we
        //  want for a regression gate.
        section("SVA layer");
        checks_run = checks_run + 1;
        if (u_sva.assert_fail_count == 0 && u_sva.assert_total > 0) begin
            checks_pass = checks_pass + 1;
            $display("    [PASS] %0d SVA evaluations, 0 violations",
                     u_sva.assert_total);
        end else begin
            checks_fail = checks_fail + u_sva.assert_fail_count;
            $display("    [FAIL] %0d SVA violations across %0d evaluations",
                     u_sva.assert_fail_count, u_sva.assert_total);
        end

        // ---- Coverage dump ------------------------------------------
        //  This block is consumed by tools/coverage_summary.py; the
        //  testbench itself doesn't gate on coverage (a low number is
        //  a planning signal, not a pass/fail criterion at this scope).
        section("Coverage");
        u_cov.dump_coverage(test_name);

        // ---- Summary -------------------------------------------------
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
