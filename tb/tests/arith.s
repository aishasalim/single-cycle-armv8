// =====================================================================
//  arith.s  --  Pure arithmetic / logical / shift stress
// ---------------------------------------------------------------------
//  Companion source for tb/tests/arith.imem.hex.
//
//  Assemble with:
//      python tools/assemble.py tb/tests/arith.s
//  (or `make asm` to regenerate every .s in tb/tests/)
//
//  Goal: exercise every ALU operation through the control + datapath
//  in a single straight-line program. No branches, no memory writes.
//  Operands picked so each result is unique and easy to read in a
//  waveform (X1 = 0xF0…, X2 = 0x0F…).
// =====================================================================

.text 0
        LDUR    X1,  [XZR, #0]          // X1 = 0xF0F0F0F0F0F0F0F0
        LDUR    X2,  [XZR, #8]          // X2 = 0x0F0F0F0F0F0F0F0F
        LDUR    X3,  [XZR, #0x10]       // X3 = 4 (shift amount)
        ADD     X4,  X1,  X2            // X4 = 0xFFFFFFFFFFFFFFFF
        SUB     X5,  X1,  X2            // X5 = 0xE1E1E1E1E1E1E1E1
        AND     X6,  X1,  X2            // X6 = 0
        ORR     X7,  X1,  X2            // X7 = 0xFFFFFFFFFFFFFFFF
        EOR     X8,  X1,  X2            // X8 = 0xFFFFFFFFFFFFFFFF
        ADDI    X9,  X1,  #0x10         // X9  = X1 + 0x10
        SUBI    X10, X1,  #1            // X10 = X1 - 1
        LSLV    X11, X1,  X3            // X11 = X1 << 4
        LSRV    X12, X1,  X3            // X12 = X1 >> 4
        B       .                       // halt sentinel

.data 0
        .org    0x00
        .quad   0xF0F0F0F0F0F0F0F0      // MEM[0x00]
        .org    0x08
        .quad   0x0F0F0F0F0F0F0F0F      // MEM[0x08]
        .org    0x10
        .quad   0x0000000000000004      // MEM[0x10]
