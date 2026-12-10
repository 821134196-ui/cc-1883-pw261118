@echo off
REM ==========================================================================
REM run_sim.bat - Windows simulation of tb_adc_merge with Icarus Verilog
REM
REM Usage:
REM     sim\run_sim.bat
REM
REM Requirements:
REM     Icarus Verilog for Windows (iverilog.exe + vvp.exe) on PATH.
REM     Download: https://github.com/steveicarus/iverilog/releases
REM     (the Windows installer can add Icarus\bin to PATH).
REM
REM Outputs (in .\build):
REM     sim.vvp                  compiled simulation
REM     sim_console.txt          full console transcript
REM     adc_merge_wave.vcd       waveform (open with GTKWave)
REM     sim_output_log.txt       independent ordered stream log
REM ==========================================================================
setlocal enabledelayedexpansion

cd /d "%~dp0.."

where iverilog >nul 2>nul
if errorlevel 1 (
    echo [ERROR] iverilog not found on PATH.
    echo         Install Icarus Verilog for Windows and enable "Add to PATH",
    echo         or run the commands from a shell where iverilog is available.
    exit /b 90
)
where vvp >nul 2>nul
if errorlevel 1 (
    echo [ERROR] vvp not found on PATH ^(comes with Icarus Verilog^).
    exit /b 91
)

if not exist build mkdir build

echo [1/2] Compiling RTL + self-checking testbench ...
iverilog -g2012 -Wall -o build\sim.vvp ^
    rtl\adc_fifo.v ^
    rtl\adc_channel.v ^
    rtl\adc_time_merge.v ^
    tb\tb_adc_merge.v
if errorlevel 1 (
    echo [ERROR] Compilation failed.
    exit /b 1
)

echo [2/2] Running self-checking simulation ...
vvp build\sim.vvp > build\sim_console.txt 2>&1
set VVP_RC=%ERRORLEVEL%

type build\sim_console.txt

echo.
findstr /C:"RESULT: PASS" build\sim_console.txt >nul
if errorlevel 1 (
    echo.
    echo [FAIL] Simulation reported errors - see build\sim_console.txt
    exit /b 2
)

echo.
echo [PASS] Simulation finished with RESULT: PASS
echo        Waveform : build\adc_merge_wave.vcd  ^(GTKWave: gtkwave build\adc_merge_wave.vcd^)
echo        Stream log: build\sim_output_log.txt
exit /b 0
