# Diagrams

ASCII / Unicode diagrams of the RTL datapath, the testbench
architecture, and the verification-environment fan-out. Kept in
the repo as plain text so they survive theme changes, render in any
markdown viewer, and grep cleanly.

For GTKWave-style live signal views, run `make wave TEST=<name>`
after `make sim`. For an interactive overview of the datapath in
relation to the control truth table, see
`docs/ARCHITECTURE.md`.

---

## 1. RTL datapath (top level)

The seven RTL blocks and the three datapath muxes (`reg2loc`,
`alusrc`, `mem2reg`) that route data between them. Every wire
shown corresponds to a named net in `rtl/SingleCycleProc.v`.

```
                       ┌────────────────────────┐
                       │   NextPClogic          │
                       │   PC+4   |  PC+imm<<2  │
                       └────────────────────────┘
                            ▲                ▲
                            │ branch/uncond  │ extimm
                            │ ALU.Zero       │
                            │                │
            ┌──────────┐    │                │
            │  PC reg  │────┴────────────────┘
            │ (negedge)│
            └──────────┘
                  │ currentpc[63:0]
                  ▼
         ┌────────────────────────┐
         │   InstructionMemory    │  ◄── $readmemh from tb/tests/*.imem.hex
         │   1024 × 32 (params)   │
         └────────────────────────┘
                  │ instruction[31:0]
                  ▼
           ┌─────────────┐                ┌──────────────────────┐
           │  control    │  signop[2:0]   │  SignExtender        │
           │  (casez     ├──────────────► │  I / D / B / CB /    │
           │   decoder)  │                │  MOVZ / NONE         │
           └─────────────┘                └──────────────────────┘
              │  │  │  │                          │ extimm[63:0]
              │  │  │  └── reg2loc                │
              │  │  └───── alusrc ────────────┐   │
              │  └──────── mem2reg ───────────┼─┐ │
              └─────────── regwrite/mem.../   │ │ │
                          uncond/branch       │ │ │
                                              │ │ │
                                              ▼ │ │
                                              ALUSrc mux ◄─────── regoutB
                                              (alusrc?           │
                                               extimm : regoutB) │
                                              │                  │
                                              ▼                  │
              ┌─────────────────────────────┐                    │
              │           ALU                │                   │
              │  AND/OR/XOR/ADD/SUB/         │  ◄── BusA = regoutA
              │  PASSB/LSL/LSR  (aluctrl[3:0])│                  │
              └─────────────────────────────┘                    │
                       │ aluout[63:0]          │ Zero            │
                       │                       │                 │
                       ▼                       ▼                 │
              ┌───────────────────┐       to NextPClogic         │
              │  DataMemory       │                              │
              │  Address=aluout   │ ◄── WriteData = regoutB      │
              │  RD=readData      │                              │
              └───────────────────┘                              │
                       │ readData                                │
                       │                                         │
                       └─────────► MemtoReg mux ◄── aluout       │
                                    (mem2reg?                    │
                                     readData :                  │
                                     aluout)                     │
                                          │                      │
                                          ▼ MemtoRegOut          │
                            ┌─────────────────────────────┐      │
                            │      RegisterFile (32×64)    │     │
                            │   RA=rm  RB=rn  RW=rd        │     │
                            │   BusA → regoutA ────────────┘     │
                            │   BusB → regoutB ──────────────────┘
                            │   BusW (input) = MemtoRegOut       │
                            │   negedge write when RegWr=1       │
                            │   X31 (XZR) read as 0              │
                            └─────────────────────────────────────┘
```

**One-cycle execution path.** Each posedge advances the PC; the
combinational fabric (IMEM → control + SignExtender → muxes →
ALU → DMEM/regfile) settles before the next edge. There are no
pipeline registers; the architectural model assumes one instruction
commits per clock.

**`MemtoRegOut` as a probe.** The wire just out of the MemtoReg
mux is the single most informative signal: it is "what the regfile
is about to commit, this cycle." The testbench snapshots it one
cycle before halt (`pre_halt_memtoreg`) so the per-test "final
result" check sees the last meaningful value, not the halt opcode's
ALU output. See Bug #3 in `docs/BUG_LOG.md`.

---

## 2. Control-signal truth table (compact)

The same table is in `docs/ARCHITECTURE.md` with byte-level encoding
details; this is the version that fits at a glance.

```
Mnemonic | reg2loc alusrc mem2reg regwrite memread memwrite branch unc_b | aluop  | signop
---------+---------------------------------------------------------------+--------+--------
LDUR     |   0       1       1       1       1       0       0     0    | ADD    | SE_D
STUR     |   1       1       0       0       0       1       0     0    | ADD    | SE_D
ADD/SUB/                                                                          
AND/ORR/ |   0       0       0       1       0       0       0     0    | per op | SE_NONE
EOR  (R) |                                                                       
LSLV/LSRV|   0       0       0       1       0       0       0     0    | LSL/LSR| SE_NONE
ADDI     |   0       1       0       1       0       0       0     0    | ADD    | SE_I
SUBI     |   0       1       0       1       0       0       0     0    | SUB    | SE_I
CBZ      |   1       0       0       0       0       0       1     0    | PASSB  | SE_CB
B        |   0       0       0       0       0       0       0     1    | (n/a)  | SE_B
MOVZ     |   0       1       0       1       0       0       0     0    | PASSB  | SE_MOVZ
NOP/HINT |   0       0       0       0       0       0       0     0    | AND    | SE_NONE
```

Every row corresponds to one `casez` branch in
`rtl/SingleCycleControl.v`. Every column is one bit drive at the
output of the control module. The SVA layer's `A4_CTRL_NOT_X` and
`A5_ALUCTRL_NOT_X` / `A6_SIGNOP_NOT_X` continuously confirm that
every entry in this table is driven to a real `0`/`1`, not `x`
or `z`.

---

## 3. Verification-environment architecture

How the testbench, RTL, and the two checker modules
(`cpu_sva`, `cpu_cov`) plug together. The "hierarchical reference"
pattern is the iverilog-12-friendly equivalent of SystemVerilog's
`bind`; same observability, same timing, simpler grammar.

```
   tb/SingleCycleProc_tb.sv  (top-level testbench module)
   ─────────────────────────────────────────────────────────────────
   │
   │  ┌────────────────────────────────────────────────────────┐
   │  │  uut : singlecycle  (DUT — rtl/SingleCycleProc.v)      │
   │  │  ┌──────────┐ ┌─────────┐ ┌──────┐ ┌────────────┐      │
   │  │  │ control  │ │ regfile │ │ ALU  │ │  DataMem   │      │
   │  │  └──────────┘ └─────────┘ └──────┘ └────────────┘      │
   │  │  ┌──────────┐ ┌─────────┐ ┌─────────────┐              │
   │  │  │  IMEM    │ │ SignExt │ │ NextPClogic │              │
   │  │  └──────────┘ └─────────┘ └─────────────┘              │
   │  └────────────────────────────────────────────────────────┘
   │           │ hierarchical refs (uut.currentpc, uut.aluctrl, ...)
   │           ▼
   │  ┌────────────────────────────────────────────────────────┐
   │  │  u_sva : cpu_sva   (tb/assertions/cpu_sva.sv)          │
   │  │   10 immediate procedural assertions, posedge CLK      │
   │  │   exposes  .assert_total  .assert_fail_count           │
   │  └────────────────────────────────────────────────────────┘
   │           │ hierarchical refs (uut.instruction, uut.zero, ...)
   │           ▼
   │  ┌────────────────────────────────────────────────────────┐
   │  │  u_cov : cpu_cov   (tb/coverage/cpu_cov.sv)            │
   │  │   7 bin-groups: opcode / ALU / SE / branch / mem /     │
   │  │   writeback / Rd                                       │
   │  │   exposes  .dump_coverage(test_name)                   │
   │  └────────────────────────────────────────────────────────┘
   │
   │  scoreboard tasks (per test):                                
   │    check_reg / check_mem / check_memtoreg / check_pc_*    
   │                                                          
   │  initial begin
   │    $readmemh into uut.imem.mem / uut.dmem.memBank
   │    release reset
   │    loop until halt sentinel B . (0x14000000)
   │    run scoreboard_<test_name>()
   │    print SVA roll-up (assert_fail_count == 0 ?)
   │    print [COV] block (tools/coverage_summary.py consumes)
   │    print RESULT: <test> PASSED/FAILED  →  Make exit code
   │  end
   └─────────────────────────────────────────────────────────────────


   make regress  →  tools/run_regression.sh
       │
       ▼
   for each tb/tests/*.imem.hex
       vvp build/sim.out +test=<name> +vcd=results/<name>.vcd
       │   stdout → results/<name>.log
       ▼
   aggregate PASS/FAIL → exit code

   make coverage →  make regress  +  tools/coverage_summary.py
       │
       ▼
   parse [COV] blocks from results/*.log
       │
       ▼
   docs/COVERAGE.md  (per-bin table + holes)
```

**Why sibling instances and not `bind`?**
`bind` directives are the textbook way to keep the assertion layer
out of the DUT's source. iverilog 12 has incomplete `bind` parsing
in the grammars we use, so we instantiate `cpu_sva` and `cpu_cov`
as siblings of the DUT and connect them with explicit hierarchical
references. The result is identical observability and timing, with
no impact on synthesizability (the assertion / coverage modules are
never part of the synthesis cone — they live in `tb/`).

---

## 4. Instruction-flow example — `LDUR X3, [XZR, #0x18]`

A walkthrough of one instruction's path through every block,
referencing the datapath diagram above. The same instruction is in
the cyc=8 row of the load/store walkthrough
(`docs/WAVEFORMS.md`).

```
                                                            (per the table in §2)
   ┌─ instruction[31:0] = 0xF84183E3 ───────────────────────────────────┐
   │                                                                    │
   │   opcode  = 11111000010   (LDUR)                                   │
   │   rn      = 11111 = X31 = XZR    (base register)                   │
   │   imm9    = 0000_0011_0           = 0x18                           │
   │   rd/rt   = 00011 = X3                                             │
   └────────────────────────────────────────────────────────────────────┘

   control      →  reg2loc=0  alusrc=1  mem2reg=1  regwrite=1
                  memread=1  memwrite=0  branch=0  unc_b=0
                  aluctrl=ADD  signop=SE_D

   SignExtender →  signop=SE_D, sign-extend imm9=0x18 → extimm = 64'h18

   RegisterFile →  rm = instruction[9:5] = 11111 = X31
                  regoutA = 0    (XZR read-as-zero contract; see SVA A8)
                  (rn = 11111 too, but regoutB is unused since alusrc=1)

   ALUSrc mux   →  alusrc=1 → ALU.BusB = extimm = 0x18

   ALU          →  aluctrl = ADD
                  aluout = BusA + BusB = 0 + 0x18 = 0x18

   DataMemory   →  Address = aluout = 0x18, MemoryRead = 1
                  readData = MEM[0x18..0x1F] (big-endian 8 bytes)

   MemtoReg mux →  mem2reg=1 → MemtoRegOut = readData

   RegisterFile →  RegWr = 1, RW = instruction[4:0] = 00011 = X3
                  (negedge CLK) X3 <= MemtoRegOut = MEM[0x18]

   NextPClogic  →  branch=0 unc_b=0  → nextpc = currentpc + 4

   (next posedge:  currentpc <= nextpc, instruction fetch continues)
```

This is exactly the path the `memory` test exercises in cyc=8 of
the walkthrough. The same five blocks (`control` → `SignExtender`
→ `RegisterFile` → `ALU` → `DataMemory` → `RegisterFile`) light up
in this order for every load, varying only in the immediate value
and destination register.

---

## 5. Regression flow

What `make regress` actually does, end-to-end:

```
   user types:  make regress
        │
        ▼
   ┌─────────────────────────────────────────────────────┐
   │  Makefile target:  regress: $(SIM_BIN)              │
   │  $(SIM_BIN) recipe runs iverilog -g2012 over:       │
   │    rtl/*.v + tb/assertions/cpu_sva.sv               │
   │           + tb/coverage/cpu_cov.sv                  │
   │           + tb/SingleCycleProc_tb.sv                │
   │  → build/sim.out                                    │
   └─────────────────────────────────────────────────────┘
        │
        ▼
   ┌─────────────────────────────────────────────────────┐
   │  bash tools/run_regression.sh                        │
   │                                                      │
   │  for each tb/tests/*.imem.hex (alphabetic):          │
   │      vvp build/sim.out +test=<name>                  │
   │                        +vcd=results/<name>.vcd      │
   │            > results/<name>.log                      │
   │      grep 'RESULT:' results/<name>.log → PASS/FAIL  │
   │      grep '[SVA_FAIL]' → SVA violation count        │
   │                                                      │
   │  print summary block, exit non-zero on any FAIL     │
   └─────────────────────────────────────────────────────┘
        │
        ▼
   regression result:  13 passed, 0 failed (of 13)
                       (or non-zero exit code on failure)

   if `make coverage`:
        │
        ▼
   ┌─────────────────────────────────────────────────────┐
   │  python3 tools/coverage_summary.py results/*.log    │
   │  parses every [COV] block, accumulates bin hits,    │
   │  writes docs/COVERAGE.md.                            │
   └─────────────────────────────────────────────────────┘
```
