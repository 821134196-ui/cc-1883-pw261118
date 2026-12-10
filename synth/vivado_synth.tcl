# ==========================================================================
# vivado_synth.tcl - Xilinx Vivado batch synthesis for adc_time_merge
#
# Windows command (from the repository root, with Vivado on PATH):
#     vivado -mode batch -source synth\vivado_synth.tcl
#
# Optional arguments / edits:
#   - Change PART below to your target device.
#   - The script creates a project under build/vivado and writes
#     build/vivado/adc_time_merge_synth.v plus utilization/timing reports.
#
# NOTE: This flow was not executed in the delivery environment (no Vivado
#       installed); the RTL itself is plain Verilog-2001 and was verified
#       with Icarus simulation and Yosys synthesis.
# ==========================================================================

set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]
set out_dir    [file join $root_dir build vivado]
file mkdir $out_dir

# Default target: Artix-7 XC7A35T on a common BASYS3-like part. Override with:
#   vivado -mode batch -source synth/vivado_synth.tcl -tclargs xc7a100tcsg324-1
set PART xc7a35tcpg236-1
if {[llength $argv] > 0} { set PART [lindex $argv 0] }

create_project adc_time_merge $out_dir -part $PART -force

add_files [glob [file join $root_dir rtl *.v]]
set_property top adc_time_merge [current_fileset]
update_compile_order -fileset sources_1

# Synthesis (no constraints are required for the RTL-only check).
synth_design -top adc_time_merge -part $PART

# Reports / outputs.
report_utilization -file [file join $out_dir utilization.rpt]
report_methodology  -file [file join $out_dir methodology.rpt]
report_timing_summary -file [file join $out_dir timing_summary.rpt]

write_checkpoint -force [file join $out_dir adc_time_merge.dcp]
write_verilog -force [file join $out_dir adc_time_merge_synth.v]

puts "Vivado synthesis finished for part $PART; outputs in $out_dir"
