# ==========================================================================
# run_sim.ps1 - Windows PowerShell simulation of tb_adc_merge (Icarus)
#
# Usage (from the repository root or any directory):
#     powershell -ExecutionPolicy Bypass -File sim\run_sim.ps1
#
# Or inside PowerShell:
#     .\sim\run_sim.ps1
#
# Requires iverilog.exe and vvp.exe on PATH (Icarus Verilog for Windows).
# Outputs land in .\build (VCD waveform + independent stream log).
# ==========================================================================

$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

if (-not (Get-Command iverilog -ErrorAction SilentlyContinue)) {
    Write-Error "iverilog not found on PATH. Install Icarus Verilog for Windows and add its bin directory to PATH."
    exit 90
}
if (-not (Get-Command vvp -ErrorAction SilentlyContinue)) {
    Write-Error "vvp not found on PATH (it ships with Icarus Verilog)."
    exit 91
}

New-Item -ItemType Directory -Force -Path build | Out-Null

Write-Host "[1/2] Compiling RTL + self-checking testbench ..."
& iverilog -g2012 -Wall -o build/sim.vvp `
    rtl/adc_fifo.v `
    rtl/adc_channel.v `
    rtl/adc_time_merge.v `
    tb/tb_adc_merge.v
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[2/2] Running self-checking simulation ..."
& vvp build/sim.vvp 2>&1 | Tee-Object -FilePath build/sim_console.txt
$vvpRc = $LASTEXITCODE

if (-not (Select-String -Path build/sim_console.txt -Pattern "RESULT: PASS" -Quiet)) {
    Write-Host ""
    Write-Host "[FAIL] Simulation reported errors - see build/sim_console.txt" -ForegroundColor Red
    exit 2
}

Write-Host ""
Write-Host "[PASS] RESULT: PASS" -ForegroundColor Green
Write-Host "       Waveform : build/adc_merge_wave.vcd"
Write-Host "       Stream log: build/sim_output_log.txt"
exit 0
