# ==========================================================================
# modelsim_run.do - ModelSim / Questa simulation of tb_adc_merge
#
# Windows command (from the repository root, with vsim on PATH):
#     vsim -c -do sim/modelsim_run.do
#
# The testbench is self-checking and prints "RESULT: PASS" / "RESULT: FAIL".
# It writes build/adc_merge_wave.vcd and build/sim_output_log.txt.
# ==========================================================================

if {![file exists build]} { file mkdir build }

if {[file exists work]} { vdel -lib work -all }
vlib work

vlog -reportprogress 300 -work work \
    rtl/adc_fifo.v \
    rtl/adc_channel.v \
    rtl/adc_time_merge.v \
    tb/tb_adc_merge.v

vsim -voptargs=+acc -t 1ps work.tb_adc_merge

# Open the VCD waveform after the run if a GUI is available; in batch mode
# the VCD file is produced by the testbench itself.
run -all

# In GUI mode you may uncomment the next lines to load the VCD:
# vcd file build/adc_merge_wave.vcd
# vcd add -r /tb_adc_merge/*

quit -f
