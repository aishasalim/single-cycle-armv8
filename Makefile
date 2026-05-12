# =====================================================================
#  ARMv8-Style Processor — Build & Verification Makefile
# ---------------------------------------------------------------------
#  Two DUTs live in this repo. Most targets default to the single-cycle
#  reference; add a `_pipe` suffix to drive the 5-stage pipelined DUT.
#
#  Single-cycle targets:
#    make build       - Compile single-cycle RTL + TB (iverilog -g2012)
#    make sim         - Run a single test on the SC DUT  (TEST=<name>)
#    make regress     - Run every test on the SC DUT, summary + exit code
#    make lint        - Lint-only compile of the SC build
#
#  Pipelined targets (Sprint A: forwarding/stall not yet implemented):
#    make build_pipe  - Compile pipelined RTL + TB
#    make sim_pipe    - Run a single test on the pipelined DUT
#    make regress_pipe- Run every test on the pipelined DUT
#    make lint_pipe   - Lint-only compile of the pipelined build
#
#  Cross-cutting:
#    make wave        - Open the produced VCD in GTKWave (must be installed)
#    make clean       - Remove build artifacts and waveforms
#    make help        - Show this help
#
#  Variables:
#    TEST=<name>      - Test program to run (without .imem.hex suffix)
#    SIM_TIMEOUT_NS   - Cycle watchdog passed to the testbench (default: 100000)
#    VERBOSE=1        - Print per-cycle PC trace from the testbench
# =====================================================================

# ---- Tooling ---------------------------------------------------------
IVERILOG ?= iverilog
VVP      ?= vvp
GTKWAVE  ?= gtkwave

# ---- Sources ---------------------------------------------------------
RTL_DIR       := rtl
PIPE_RTL_DIR  := rtl_pipe
TB_DIR        := tb
TESTS_DIR     := $(TB_DIR)/tests
BUILD_DIR     := build
RESULTS_DIR   := results

RTL_SRCS := \
    $(RTL_DIR)/ALU.v \
    $(RTL_DIR)/DataMemory.v \
    $(RTL_DIR)/InstructionMemory.v \
    $(RTL_DIR)/NextPClogic.v \
    $(RTL_DIR)/RegisterFile.v \
    $(RTL_DIR)/SignExtender.v \
    $(RTL_DIR)/SingleCycleControl.v \
    $(RTL_DIR)/SingleCycleProc.v

# Pipelined DUT reuses every block in $(RTL_DIR) EXCEPT SingleCycleProc.v
# (which is the single-cycle top). The four pipeline registers and the
# new top live in $(PIPE_RTL_DIR).
PIPE_REUSE_SRCS := \
    $(RTL_DIR)/ALU.v \
    $(RTL_DIR)/DataMemory.v \
    $(RTL_DIR)/InstructionMemory.v \
    $(RTL_DIR)/RegisterFile.v \
    $(RTL_DIR)/SignExtender.v \
    $(RTL_DIR)/SingleCycleControl.v

PIPE_RTL_SRCS := \
    $(PIPE_RTL_DIR)/IFID_reg.v \
    $(PIPE_RTL_DIR)/IDEX_reg.v \
    $(PIPE_RTL_DIR)/EXMEM_reg.v \
    $(PIPE_RTL_DIR)/MEMWB_reg.v \
    $(PIPE_RTL_DIR)/PipelinedProc.v

SVA_SRCS := \
    $(TB_DIR)/assertions/cpu_sva.sv

COV_SRCS := \
    $(TB_DIR)/coverage/cpu_cov.sv

TB_SRC       := $(TB_DIR)/SingleCycleProc_tb.sv
TB_PIPE_SRC  := $(TB_DIR)/PipelinedProc_tb.sv

SIM_BIN       := $(BUILD_DIR)/sim.out
SIM_PIPE_BIN  := $(BUILD_DIR)/sim_pipe.out
IFLAGS        := -g2012 -Wall -Wno-timescale

# ---- User-settable ---------------------------------------------------
TEST           ?= program1
SIM_TIMEOUT_NS ?= 100000
VERBOSE        ?= 0

PLUSARGS := +test=$(TEST) +timeout=$(SIM_TIMEOUT_NS)
ifeq ($(VERBOSE),1)
  PLUSARGS += +verbose=1
endif

.DEFAULT_GOAL := help

# ---- Build (single-cycle) --------------------------------------------
$(SIM_BIN): $(RTL_SRCS) $(SVA_SRCS) $(COV_SRCS) $(TB_SRC)
	@mkdir -p $(BUILD_DIR)
	@echo "[build]  iverilog -> $@"
	@$(IVERILOG) $(IFLAGS) -o $@ -s SingleCycleProc_tb \
	    $(RTL_SRCS) $(SVA_SRCS) $(COV_SRCS) $(TB_SRC)

build: $(SIM_BIN) ## Compile single-cycle RTL + testbench
.PHONY: build

# ---- Build (pipelined) -----------------------------------------------
$(SIM_PIPE_BIN): $(PIPE_REUSE_SRCS) $(PIPE_RTL_SRCS) $(TB_PIPE_SRC)
	@mkdir -p $(BUILD_DIR)
	@echo "[build]  iverilog -> $@ (pipelined)"
	@$(IVERILOG) $(IFLAGS) -o $@ -s PipelinedProc_tb \
	    $(PIPE_REUSE_SRCS) $(PIPE_RTL_SRCS) $(TB_PIPE_SRC)

build_pipe: $(SIM_PIPE_BIN) ## Compile pipelined RTL + testbench
.PHONY: build_pipe

# ---- Simulate (single-cycle) -----------------------------------------
sim: $(SIM_BIN) ## Run single test (TEST=<name>) on single-cycle DUT
	@mkdir -p $(RESULTS_DIR)
	@echo "[sim]    test=$(TEST)"
	@$(VVP) $(SIM_BIN) $(PLUSARGS) +vcd=$(RESULTS_DIR)/$(TEST).vcd
.PHONY: sim

# ---- Simulate (pipelined) --------------------------------------------
sim_pipe: $(SIM_PIPE_BIN) ## Run single test on pipelined DUT
	@mkdir -p $(RESULTS_DIR)
	@echo "[sim]    test=$(TEST) (pipelined)"
	@$(VVP) $(SIM_PIPE_BIN) $(PLUSARGS) +vcd=$(RESULTS_DIR)/$(TEST)_pipe.vcd
.PHONY: sim_pipe

# ---- Waveform --------------------------------------------------------
wave: ## Open waveform for last $(TEST) run in GTKWave
	@if [ ! -f $(RESULTS_DIR)/$(TEST).vcd ]; then \
	    echo "No waveform at $(RESULTS_DIR)/$(TEST).vcd. Run 'make sim TEST=$(TEST)' first."; \
	    exit 1; \
	fi
	@if ! command -v $(GTKWAVE) >/dev/null 2>&1; then \
	    echo "gtkwave not found. Install with: brew install --cask gtkwave"; \
	    echo "Waveform is at: $(RESULTS_DIR)/$(TEST).vcd"; \
	    exit 0; \
	fi
	@$(GTKWAVE) $(RESULTS_DIR)/$(TEST).vcd >/dev/null 2>&1 &
.PHONY: wave

# ---- Regression ------------------------------------------------------
regress: $(SIM_BIN) ## Run all tests on single-cycle DUT, summary + exit
	@mkdir -p $(RESULTS_DIR)
	@bash tools/run_regression.sh

regress_pipe: $(SIM_PIPE_BIN) ## Run all tests on pipelined DUT, summary + exit
	@mkdir -p $(RESULTS_DIR)
	@DUT=pipe SIM_BIN=$(SIM_PIPE_BIN) bash tools/run_regression.sh
.PHONY: regress regress_pipe

ASM     ?= python3 tools/assemble.py
ASM_SRCS := $(wildcard $(TESTS_DIR)/*.s)
ASM_IMEM := $(ASM_SRCS:.s=.imem.hex)

asm: $(ASM_IMEM) ## Assemble every tb/tests/*.s -> .imem.hex / .dmem.hex
.PHONY: asm

# Pattern rule: <name>.s -> <name>.imem.hex (and .dmem.hex if present)
$(TESTS_DIR)/%.imem.hex: $(TESTS_DIR)/%.s tools/assemble.py
	@$(ASM) $<

asm-selftest: ## Run the assembler's encoder regression
	@$(ASM) --self-test
.PHONY: asm-selftest

asm-roundtrip: ## Re-assemble every .s and confirm machine code matches checked-in .imem.hex
	@echo "[asm]    machine-code round-trip check"
	@python3 tools/assemble.py --roundtrip $(ASM_SRCS)
.PHONY: asm-roundtrip

fail-summary: ## Grep results/*.log for [FAIL] lines (debug helper)
	@if [ ! -d $(RESULTS_DIR) ]; then \
	    echo "No results yet; run 'make regress' first."; exit 0; \
	fi
	@found=0; \
	for f in $(RESULTS_DIR)/*.log; do \
	    if grep -q '\[FAIL\]' $$f 2>/dev/null; then \
	        echo "--- $$f"; grep '\[FAIL\]' $$f; found=1; \
	    fi; \
	done; \
	if [ $$found -eq 0 ]; then echo "No [FAIL] lines in any log."; fi
.PHONY: fail-summary

# ---- Lint ------------------------------------------------------------
lint: ## Compile-only lint pass (single-cycle)
	@mkdir -p $(BUILD_DIR)
	@echo "[lint]   iverilog (compile-only, single-cycle)"
	@$(IVERILOG) $(IFLAGS) -o /dev/null -s SingleCycleProc_tb \
	    $(RTL_SRCS) $(SVA_SRCS) $(COV_SRCS) $(TB_SRC) && \
	    echo "[lint]   clean."
.PHONY: lint

lint_pipe: ## Compile-only lint pass (pipelined)
	@mkdir -p $(BUILD_DIR)
	@echo "[lint]   iverilog (compile-only, pipelined)"
	@$(IVERILOG) $(IFLAGS) -o /dev/null -s PipelinedProc_tb \
	    $(PIPE_REUSE_SRCS) $(PIPE_RTL_SRCS) $(TB_PIPE_SRC) && \
	    echo "[lint]   clean."
.PHONY: lint_pipe

coverage: regress ## Run regression, then aggregate [COV] blocks into docs/COVERAGE.md
	@python3 tools/coverage_summary.py $(RESULTS_DIR)/*.log \
	    --out docs/COVERAGE.md
.PHONY: coverage

# ---- Clean -----------------------------------------------------------
clean: ## Remove build/ and results/
	@rm -rf $(BUILD_DIR) $(RESULTS_DIR)
	@rm -f *.vcd SingleCycleProc
	@echo "[clean]  removed build artifacts."
.PHONY: clean

# ---- Help ------------------------------------------------------------
help: ## Show available targets
	@awk 'BEGIN {FS = ":.*##"; printf "Targets:\n"} \
	     /^[a-zA-Z_-]+:.*?##/ {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}' \
	     $(MAKEFILE_LIST)
	@echo ""
	@echo "Variables:"
	@echo "  TEST=<name>     Test to run from tb/tests/<name>.imem.hex (default: program1)"
	@echo "  VERBOSE=1       Print per-cycle PC trace"
	@echo ""
	@echo "Examples:"
	@echo "  make build"
	@echo "  make sim TEST=program1"
	@echo "  make sim TEST=program2 VERBOSE=1"
	@echo "  make regress"
.PHONY: help
