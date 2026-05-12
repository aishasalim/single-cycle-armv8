#!/usr/bin/env bash
# =====================================================================
#  run_regression.sh
# ---------------------------------------------------------------------
#  Discovers every tb/tests/<name>.imem.hex, runs it through the
#  compiled simulator, and prints a one-line PASS/FAIL summary per
#  test plus an aggregate result. Exit code is non-zero on any failure
#  so CI/`make regress` reports a build break.
#
#  Notes:
#    * Expects `make build` has been run (or runs it).
#    * Per-test simulation logs land in results/<test>.log.
#    * Per-test waveforms land in results/<test>.vcd.
#    * Written for portability (works on macOS bash 3.2; no `mapfile`).
# =====================================================================
set -o pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BUILD_DIR="build"
RESULTS_DIR="results"
TESTS_DIR="tb/tests"

# DUT selector ($DUT) and sim binary ($SIM_BIN) can be overridden by the
# caller (see Makefile's `regress_pipe` target). Defaults are the
# single-cycle DUT to preserve the existing `make regress` semantics.
DUT="${DUT:-sc}"
SIM_BIN="${SIM_BIN:-$BUILD_DIR/sim.out}"

# When running the pipelined regression, prefix logs / VCDs with the
# DUT tag so two consecutive `make regress` + `make regress_pipe` runs
# don't clobber each other.
case "$DUT" in
    sc)   LOG_SUFFIX=".log";       VCD_SUFFIX=".vcd";       DUT_LABEL="single-cycle" ;;
    pipe) LOG_SUFFIX="_pipe.log";  VCD_SUFFIX="_pipe.vcd";  DUT_LABEL="pipelined"   ;;
    *)    echo "[regress] unknown DUT='$DUT' (expected: sc, pipe)" >&2; exit 2 ;;
esac

mkdir -p "$RESULTS_DIR"

if [ ! -f "$SIM_BIN" ]; then
    echo "[regress] sim binary missing ($SIM_BIN); building..."
    if [ "$DUT" = "pipe" ]; then
        make build_pipe >/dev/null
    else
        make build >/dev/null
    fi
fi

# Collect tests by stripping the .imem.hex suffix. Portable across
# bash 3.2 (no `mapfile`), tolerates spaces in filenames.
TESTS=()
while IFS= read -r f; do
    [ -z "$f" ] && continue
    TESTS+=("$(basename "$f" .imem.hex)")
done < <(ls "$TESTS_DIR"/*.imem.hex 2>/dev/null | sort)

if [ "${#TESTS[@]}" -eq 0 ]; then
    echo "[regress] no tests found under $TESTS_DIR/" >&2
    exit 1
fi

echo "=========================================================="
echo " Regression: ${#TESTS[@]} test(s)  [DUT: $DUT_LABEL]"
echo "=========================================================="

total_pass=0
total_fail=0
failed_tests=()

for t in "${TESTS[@]}"; do
    log="$RESULTS_DIR/${t}${LOG_SUFFIX}"
    vcd="$RESULTS_DIR/${t}${VCD_SUFFIX}"

    if ! vvp "$SIM_BIN" "+test=$t" "+vcd=$vcd" > "$log" 2>&1; then
        echo "  [ERROR] $t  (simulator exited with non-zero status; see $log)"
        total_fail=$((total_fail + 1))
        failed_tests+=("$t")
        continue
    fi

    # The testbench prints a single line `RESULT: <test> PASSED|FAILED ...`
    # right before $finish.
    result_line=$(grep -E "^RESULT: $t " "$log" | tail -n 1)
    if [[ -z "$result_line" ]]; then
        echo "  [ERROR] $t  (no RESULT line in $log)"
        total_fail=$((total_fail + 1))
        failed_tests+=("$t")
    elif [[ "$result_line" == *"PASSED"* ]]; then
        echo "  [PASS]  $result_line"
        total_pass=$((total_pass + 1))
    else
        echo "  [FAIL]  $result_line"
        total_fail=$((total_fail + 1))
        failed_tests+=("$t")
    fi
done

echo "----------------------------------------------------------"
echo " Totals: $total_pass passed, $total_fail failed (of ${#TESTS[@]})"
echo "=========================================================="

if [ "$total_fail" -gt 0 ]; then
    echo "Failed tests: ${failed_tests[*]}"
    echo "Logs: $RESULTS_DIR/<test>.log"
    exit 1
fi
exit 0
