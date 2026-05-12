// =====================================================================
//  immediate.s  --  Immediate generation, focused on MOVZ
// ---------------------------------------------------------------------
//  Companion source for tb/tests/immediate.imem.hex.
//
//  Build a full 64-bit constant the canonical ARMv8 way:
//      MOVZ X1, #0x1234                ; low half (hw=0)
//      MOVZ X2, #0x5678, LSL #16
//      MOVZ X3, #0xABCD, LSL #32
//      MOVZ X4, #0xFFFF, LSL #48
//      ORR/ORR/ORR …                   ; fold them together
//
//  Final X9 = 0xFFFF_ABCD_5678_1234.
// =====================================================================

.text 0
        MOVZ    X1, #0x1234                 // X1 = 0x...........1234
        MOVZ    X2, #0x5678, LSL #16        // X2 = 0x......5678....
        MOVZ    X3, #0xABCD, LSL #32        // X3 = 0x...ABCD........
        MOVZ    X4, #0xFFFF, LSL #48        // X4 = 0xFFFF...........
        ADDI    X5, X1, #0x100              // X5 = X1 + 0x100
        SUBI    X6, X1, #1                  // X6 = X1 - 1
        ORR     X7, X1, X2                  // X7 = low  half combined
        ORR     X8, X3, X4                  // X8 = high half combined
        ORR     X9, X7, X8                  // X9 = full 64-bit constant
        B       .
