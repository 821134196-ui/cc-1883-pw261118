#!/usr/bin/env bash
# ==========================================================================
# run_sim.sh - Linux/macOS simulation entry point (also used to verify the
#              delivery in the build environment with Icarus Verilog 11).
# Usage:  bash sim/run_sim.sh
# ==========================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p build

if ! command -v iverilog >/dev/null 2>&1; then
    echo "[ERROR] iverilog not found. Install Icarus Verilog (apt: iverilog)." >&2
    exit 90
fi
if ! command -v vvp >/dev/null 2>&1; then
    echo "[ERROR] vvp not found (ships with iverilog)." >&2
    exit 91
fi

echo "[1/2] Compiling RTL + self-checking testbench ..."
iverilog -g2012 -Wall -o build/sim.vvp \
    rtl/adc_fifo.v \
    rtl/adc_channel.v \
    rtl/adc_time_merge.v \
    tb/tb_adc_merge.v

echo "[2/2] Running self-checking simulation ..."
if command -v tee >/dev/null 2>&1; then
    vvp build/sim.vvp 2>&1 | tee build/sim_console.txt
else
    vvp build/sim.vvp | tee build/sim_console.txt
fi

if ! grep -q "RESULT: PASS" build/sim_console.txt; then
    echo "[FAIL] See build/sim_console.txt" >&2
    exit 2
fi

echo
echo "[PASS] Waveform : build/adc_merge_wave.vcd"
echo "       Stream log: build/sim_output_log.txt"
