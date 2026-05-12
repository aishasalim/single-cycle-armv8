`timescale 1ns / 1ps
// =====================================================================
//  control
// ---------------------------------------------------------------------
//  Combinational instruction decoder. Produces the per-cycle control
//  signal vector for every supported instruction.
//
//  Inputs
//    opcode [10:0]   instruction[31:21]   primary decode field.
//    op2    [5:0]    instruction[15:10]   secondary decode (used to
//                                          tell LSLV apart from LSRV
//                                          inside the shared
//                                          data-processing 2-source
//                                          opcode).
//
//  Outputs (one bit each unless noted)
//    reg2loc         Pick instruction[4:0] as the second register
//                    read address (Rt for STUR / CBZ); else use
//                    instruction[20:16] (Rm).
//    alusrc          ALU B-input = sign-extended immediate (1) or
//                    register-file BusB (0).
//    mem2reg         Writeback source = data memory readData (1) or
//                    ALU result (0).
//    regwrite        Commit BusW to register file on falling edge.
//    memread         Enable synchronous data-memory read.
//    memwrite        Enable synchronous data-memory write.
//    branch          Conditional-branch enable (CBZ).
//    uncond_branch   Unconditional-branch enable (B).
//    aluop  [3:0]    ALU operation selector (`ALU_*` codes).
//    signop [2:0]    Sign-extender format selector (`SE_*` codes).
//
//  Decode strategy
//    * `casez` matches opcode[10:0] against the patterns listed
//      below. Any unmatched opcode (or matched `OPCODE_HINT`) leaves
//      the safe defaults from the head of the always block —
//      effectively a no-op: PC += 4, no architectural state writes.
//    * Every output is driven to a real 0/1 in every branch (no
//      `1'bz` anywhere) — synthesisable as-is, and the assertion
//      layer can rely on observable values.
//    * `memread` and `memwrite` are mutually exclusive by
//      construction; a planned bind-time SVA checks this.
//
//  Supported instruction summary (full truth table in
//  `docs/ARCHITECTURE.md`):
//
//    Family        Mnemonics                  Notes
//    ----------    ------------------------   ---------------------
//    R-type ALU    AND, ORR, EOR, ADD, SUB    register-register
//    Shift R-type  LSLV, LSRV                 op2 sub-decode
//    I-type ALU    ADDI, SUBI                 imm12 sign-extended
//    Memory        LDUR, STUR                 imm9 byte offset
//    Branch        B (uncond), CBZ            imm26/imm19 << 2
//    HINT          NOP (0xD503201F)           side-effect-free
//    CMP (alias)   SUBS XZR,Xn,Xm             reuses SUBREG decode;
//                                              write to XZR is
//                                              dropped at read port
// =====================================================================

// ----- ALU op codes (mirror rtl/ALU.v) -------------------------------
`define ALU_AND   4'b0000
`define ALU_OR    4'b0001
`define ALU_ADD   4'b0010
`define ALU_SUB   4'b0110
`define ALU_PASSB 4'b0111
`define ALU_XOR   4'b1000
`define ALU_LSL   4'b1001
`define ALU_LSR   4'b1010

// ----- Sign-extension modes (mirror rtl/SignExtender.v) --------------
`define SE_I      3'b000
`define SE_D      3'b001
`define SE_B      3'b010
`define SE_CB     3'b011
`define SE_MOVZ   3'b100
`define SE_NONE   3'b111

// ----- Opcode patterns (instruction[31:21]) --------------------------
//  R-type shifted-register logical (sf=1, shift=00, N=0):
//    bits[31:21] = sf | opc[2] | 01010 | shift[2] | 00
//    opc: 00 AND, 01 ORR, 10 EOR
`define OPCODE_ANDREG 11'b?0001010???
`define OPCODE_ORRREG 11'b?0101010???
`define OPCODE_EORREG 11'b?1001010???

//  R-type ADD/SUB (shifted register, S=0 or 1 — `?` on bit 29 also
//  lets the SUBS-form decode here, which is how CMP rides in):
`define OPCODE_ADDREG 11'b?0?01011???
`define OPCODE_SUBREG 11'b?1?01011???

//  I-type ADD/SUB (imm12):
`define OPCODE_ADDIMM 11'b?0?10001???
`define OPCODE_SUBIMM 11'b?1?10001???

//  Data-processing 2-source — shared opcode for LSLV/LSRV.
//  Distinguish via op2 = instruction[15:10]:
//    6'b001000 = LSLV, 6'b001001 = LSRV.
`define OPCODE_SHIFT  11'b?0011010110

//  Branches:
`define OPCODE_B      11'b?00101?????
`define OPCODE_CBZ    11'b?011010????

//  Loads / stores:
`define OPCODE_LDUR   11'b??111000010
`define OPCODE_STUR   11'b??111000000

//  Move-wide (immediate) — MOVZ Xd, #imm16, LSL #(hw*16):
//    bits[31:21] = sf | opc[2] | 100101 | hw[2]
//    With opc = 10 (MOVZ) and sf = 1, the four hw variants give
//    opcodes 11010010100..11010010111 (covered by the `??` on hw).
`define OPCODE_MOVZ   11'b?10100101??

//  HINT class — NOP, YIELD, WFE, etc. Encoded as 0xD503201F for NOP.
`define OPCODE_HINT   11'b11010101000


module control(
    output reg       reg2loc,
    output reg       alusrc,
    output reg       mem2reg,
    output reg       regwrite,
    output reg       memread,
    output reg       memwrite,
    output reg       branch,
    output reg       uncond_branch,
    output reg [3:0] aluop,
    output reg [2:0] signop,
    input      [10:0] opcode,
    input      [5:0]  op2
);

    always @(*) begin
        // Safe defaults: every signal drives a real 0/known value.
        // Any unmatched opcode becomes an architectural no-op.
        reg2loc       = 1'b0;
        alusrc        = 1'b0;
        mem2reg       = 1'b0;
        regwrite      = 1'b0;
        memread       = 1'b0;
        memwrite      = 1'b0;
        branch        = 1'b0;
        uncond_branch = 1'b0;
        aluop         = `ALU_AND;
        signop        = `SE_NONE;

        casez (opcode)
            // ---- R-type logical / arithmetic ---------------------
            `OPCODE_ANDREG: begin
                regwrite = 1'b1;
                aluop    = `ALU_AND;
            end
            `OPCODE_ORRREG: begin
                regwrite = 1'b1;
                aluop    = `ALU_OR;
            end
            `OPCODE_EORREG: begin
                regwrite = 1'b1;
                aluop    = `ALU_XOR;
            end
            `OPCODE_ADDREG: begin
                regwrite = 1'b1;
                aluop    = `ALU_ADD;
            end
            `OPCODE_SUBREG: begin
                // Also matches SUBS (bit 29 = 1). CMP Xn,Xm is the
                // alias SUBS XZR,Xn,Xm; when Rd == 31 the regfile
                // read port forces XZR to zero, so the write is
                // architecturally invisible.
                regwrite = 1'b1;
                aluop    = `ALU_SUB;
            end

            // ---- Shift (data-processing 2-source) ----------------
            `OPCODE_SHIFT: begin
                case (op2)
                    6'b001000: begin       // LSLV Xd, Xn, Xm
                        regwrite = 1'b1;
                        aluop    = `ALU_LSL;
                    end
                    6'b001001: begin       // LSRV Xd, Xn, Xm
                        regwrite = 1'b1;
                        aluop    = `ALU_LSR;
                    end
                    default: begin
                        // Unsupported 2-source variant (e.g. UDIV,
                        // SDIV, RORV) — silently demote to no-op so
                        // we don't corrupt architectural state.
                        regwrite = 1'b0;
                    end
                endcase
            end

            // ---- I-type ALU --------------------------------------
            `OPCODE_ADDIMM: begin
                alusrc   = 1'b1;
                regwrite = 1'b1;
                aluop    = `ALU_ADD;
                signop   = `SE_I;
            end
            `OPCODE_SUBIMM: begin
                alusrc   = 1'b1;
                regwrite = 1'b1;
                aluop    = `ALU_SUB;
                signop   = `SE_I;
            end

            // ---- Memory ------------------------------------------
            `OPCODE_LDUR: begin
                alusrc   = 1'b1;
                mem2reg  = 1'b1;
                regwrite = 1'b1;
                memread  = 1'b1;
                aluop    = `ALU_ADD;
                signop   = `SE_D;
            end
            `OPCODE_STUR: begin
                reg2loc  = 1'b1;
                alusrc   = 1'b1;
                memwrite = 1'b1;
                aluop    = `ALU_ADD;
                signop   = `SE_D;
            end

            // ---- Branches ----------------------------------------
            `OPCODE_CBZ: begin
                reg2loc = 1'b1;
                branch  = 1'b1;
                aluop   = `ALU_PASSB;  // BusW = Rt; Zero asserts iff Rt == 0
                signop  = `SE_CB;
            end
            `OPCODE_B: begin
                uncond_branch = 1'b1;
                signop        = `SE_B;
            end

            // ---- Move-wide (MOVZ) --------------------------------
            `OPCODE_MOVZ: begin
                // Treat the sign-extender output (already shifted by
                // hw * 16) as the source. ALU_PASSB routes BusB →
                // BusW unchanged; alusrc=1 routes extimm into BusB.
                alusrc   = 1'b1;
                regwrite = 1'b1;
                aluop    = `ALU_PASSB;
                signop   = `SE_MOVZ;
            end

            // ---- HINT / NOP --------------------------------------
            `OPCODE_HINT: begin
                // Leave defaults — PC += 4, no architectural writes.
            end

            // ---- Unknown opcode → defaults (no-op) ---------------
            default: ;
        endcase
    end

endmodule
