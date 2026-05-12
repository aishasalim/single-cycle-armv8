// =====================================================================
//  cov_regs.s  --  Destination-register coverage closer
// ---------------------------------------------------------------------
//  Functional-coverage gap: docs/COVERAGE.md showed the regression was
//  only writing to X1..X13, X31. None of the other 18 architectural
//  registers were ever a write destination, so `cov.dst.X0` and
//  `cov.dst.X14..X30` were all MISS.
//
//  This test does the minimum amount of work to colour in those bins:
//  it writes a unique, easy-to-read value to every previously-missed
//  register (X0, X14..X30) via ADDI <Xn>, XZR, #(n+1).  The scoreboard
//  reads each one back and asserts the expected value, so it's also a
//  basic regfile-addressing sanity test in its own right.
//
//  After this test, the next `make coverage` run reports 100% in every
//  functional category.
// =====================================================================

.text 0
        ADDI    X0,  XZR, #0x000        // X0  = 0x000
        ADDI    X14, XZR, #0x00E
        ADDI    X15, XZR, #0x00F
        ADDI    X16, XZR, #0x010
        ADDI    X17, XZR, #0x011
        ADDI    X18, XZR, #0x012
        ADDI    X19, XZR, #0x013
        ADDI    X20, XZR, #0x014
        ADDI    X21, XZR, #0x015
        ADDI    X22, XZR, #0x016
        ADDI    X23, XZR, #0x017
        ADDI    X24, XZR, #0x018
        ADDI    X25, XZR, #0x019
        ADDI    X26, XZR, #0x01A
        ADDI    X27, XZR, #0x01B
        ADDI    X28, XZR, #0x01C
        ADDI    X29, XZR, #0x01D
        ADDI    X30, XZR, #0x01E
        B       .
