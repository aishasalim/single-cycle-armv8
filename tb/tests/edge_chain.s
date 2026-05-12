// =====================================================================
//  edge_chain.s  --  Back-to-back dependent arithmetic chain
// ---------------------------------------------------------------------
//  Each instruction reads what the previous one wrote — this is the
//  test that would fail loudly if the regfile's "negedge write,
//  combinational read" timing drifted (e.g. someone moved the write
//  to posedge, or added a write-skew).
// =====================================================================

.text 0
        ADDI    X1,  XZR, #1              // X1 = 1                  (seed)
        ADDI    X2,  X1,  #2              // X2 = X1 + 2 =  3
        ADDI    X3,  X2,  #3              // X3 = X2 + 3 =  6
        ADDI    X4,  X3,  #4              // X4 = X3 + 4 = 10
        ADDI    X5,  X4,  #5              // X5 = X4 + 5 = 15
        SUB     X6,  X5,  X4              // X6 = X5 - X4 =  5
        SUB     X7,  X6,  X3              // X7 = X6 - X3 = -1  (wrap)
        ADD     X8,  X7,  X2              // X8 = X7 + X2 =  2  (across wrap)
        ADD     X9,  X8,  X1              // X9 = X8 + X1 =  3
        ADD     X10, X9,  X9              // X10 = X9 + X9 = 6  (same-reg both ports)
        B       .

// No initial data needed — every operand comes from ADDI-from-XZR
// inside the program itself.
