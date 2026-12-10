#!/usr/bin/env bash
# ==========================================================================
# run_synth.sh - Yosys synthesis entry point (Linux/macOS / MSYS2)
# Usage:  bash synth/run_synth.sh
# ==========================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p build

if ! command -v yosys >/dev/null 2>&1; then
    echo "[ERROR] yosys not found. Install Yosys (apt: yosys)." >&2
    exit 90
fi

echo "Running Yosys synthesis (synth/synth_yosys.ys) ..."
# Pass the script as a positional argument: this is the portable form
# (some Yosys builds define -c as "Tcl script", while -s is the .ys flag).
yosys synth/synth_yosys.ys 2>&1 | tee build/yosys_synth.log

if grep -q '\$_LATCH' build/adc_time_merge_synth.v; then
    echo "[FAIL] Latch cells found in synthesized netlist." >&2
    exit 3
fi

echo
echo "[PASS] Synthesis complete: build/adc_time_merge_synth.v"
