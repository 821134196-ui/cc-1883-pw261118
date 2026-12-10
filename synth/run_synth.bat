@echo off
REM ==========================================================================
REM run_synth.bat - Yosys synthesis for Windows
REM
REM Usage:
REM     synth\run_synth.bat
REM
REM Requires Yosys (yosys.exe) on PATH: https://yosyshq.net/yosys/
REM Output: build\adc_time_merge_synth.v (generic gate netlist)
REM         build\yosys_synth.log
REM
REM For a vendor flow use the Vivado script instead:
REM     vivado -mode batch -source synth\vivado_synth.tcl
REM ==========================================================================
setlocal

cd /d "%~dp0.."

where yosys >nul 2>nul
if errorlevel 1 (
    echo [ERROR] yosys not found on PATH. Install Yosys or use synth\vivado_synth.tcl.
    exit /b 90
)

if not exist build mkdir build

echo Running Yosys synthesis (synth\synth_yosys.ys) ...
REM Pass the script as a positional argument (portable across Yosys builds;
REM in some builds "-c" means a Tcl script, not a .ys command script).
yosys synth\synth_yosys.ys > build\yosys_synth.log 2>&1
if errorlevel 1 (
    echo [ERROR] Yosys failed; last log lines:
    type build\yosys_synth.log
    exit /b 1
)

findstr /C:"$_LATCH" build\adc_time_merge_synth.v >nul 2>nul
if not errorlevel 1 (
    echo [ERROR] Latch cells found in synthesized netlist - RTL must be latch-free.
    exit /b 3
)

echo.
echo [PASS] Synthesis complete: build\adc_time_merge_synth.v
echo        Log: build\yosys_synth.log
findstr /C:"Number of cells" build\yosys_synth.log | more
exit /b 0
