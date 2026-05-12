`timescale 1ns / 1ps
// =====================================================================
//  DataMemory
// ---------------------------------------------------------------------
//  Byte-addressable data memory used by LDUR / STUR. 64-bit accesses
//  are stored in big-endian byte order (byte at lowest address holds
//  the MSB of the 64-bit value), preserving the layout assumed by
//  the testbench's `.dmem.hex` files and the matching scoreboard
//  reads.
//
//  Inputs
//    Address     [63:0]   Byte address (LDUR/STUR are unaligned but
//                         all current tests use 8-byte alignment).
//    WriteData   [63:0]   Store data (STUR).
//    MemoryRead           Enable synchronous read on posedge Clock.
//    MemoryWrite          Enable synchronous write on posedge Clock.
//    Clock                System clock.
//
//  Outputs
//    ReadData    [63:0]   Last loaded word (registered output).
//
//  Behaviour / timing
//    * Reads and writes both fire on posedge of Clock — so a STUR
//      and LDUR in the same cycle to the same address would race;
//      the architecture never produces this pattern (only one of
//      MemoryRead/MemoryWrite is asserted per cycle by control).
//    * The #3 NBA delay on writes makes the order-of-commit visible
//      in waveforms and matches the regfile/PC delay convention.
//    * Default initial contents = 0; preloaded by the testbench via
//      `$readmemh("...dmem.hex", uut.dmem.memBank)` using @<addr>
//      directives for sparse layout.
//
//  Parameters
//    MEM_DEPTH_BYTES  Storage size in bytes (default 1024 = 1 KiB).
//                     Choose a power of two; `Address` is used as a
//                     plain index, so the high bits are silently
//                     truncated when MEM_DEPTH_BYTES < 2^64.
// =====================================================================
module DataMemory #(
    parameter integer MEM_DEPTH_BYTES = 1024
) (
    output reg [63:0]  ReadData,
    input      [63:0]  Address,
    input      [63:0]  WriteData,
    input              MemoryRead,
    input              MemoryWrite,
    input              Clock
);

    // Byte storage (public name so tb hierarchical $readmemh works)
    reg [7:0] memBank [0:MEM_DEPTH_BYTES-1];

    integer i;
    initial begin
        for (i = 0; i < MEM_DEPTH_BYTES; i = i + 1) memBank[i] = 8'h00;
        // Initialize the registered ReadData output. Without this,
        // ReadData carries 'x' until the first LDUR commits its NBA,
        // and any combinational consumer (MemtoRegOut, even with
        // mem2reg=0) can see X bits during the first posedge active
        // region — which the SVA layer correctly flags.
        ReadData = 64'h0;
    end

    // Big-endian read (MSB at lowest byte address).
    always @(posedge Clock) begin
        if (MemoryRead) begin
            ReadData[63:56] <= memBank[Address    ];
            ReadData[55:48] <= memBank[Address + 1];
            ReadData[47:40] <= memBank[Address + 2];
            ReadData[39:32] <= memBank[Address + 3];
            ReadData[31:24] <= memBank[Address + 4];
            ReadData[23:16] <= memBank[Address + 5];
            ReadData[15: 8] <= memBank[Address + 6];
            ReadData[ 7: 0] <= memBank[Address + 7];
        end
    end

    // Big-endian write; #3 NBA matches PC / regfile commit delay.
    always @(posedge Clock) begin
        if (MemoryWrite) begin
            memBank[Address    ] <= #3 WriteData[63:56];
            memBank[Address + 1] <= #3 WriteData[55:48];
            memBank[Address + 2] <= #3 WriteData[47:40];
            memBank[Address + 3] <= #3 WriteData[39:32];
            memBank[Address + 4] <= #3 WriteData[31:24];
            memBank[Address + 5] <= #3 WriteData[23:16];
            memBank[Address + 6] <= #3 WriteData[15: 8];
            memBank[Address + 7] <= #3 WriteData[ 7: 0];
        end
    end

endmodule
