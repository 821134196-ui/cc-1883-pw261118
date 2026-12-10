# ==========================================================================
# Top-level convenience Makefile (GNU make; works on Linux and on Windows
# under MSYS2/Git-Bash with iverilog/yosys installed).
#
#   make sim     # compile + self-checking simulation (Icarus)
#   make synth   # generic Yosys synthesis
#   make clean   # remove build artifacts
#
# Windows CMD/PowerShell users without make should use sim\run_sim.bat or
# sim\run_sim.ps1 and synth\run_synth.bat instead.
# ==========================================================================

IVERILOG ?= iverilog
VVP      ?= vvp
YOSYS    ?= yosys

RTL  := rtl/adc_fifo.v rtl/adc_channel.v rtl/adc_time_merge.v
TB   := tb/tb_adc_merge.v
BUILD := build
SIM_VVP := $(BUILD)/sim.vvp
CONSOLE := $(BUILD)/sim_console.txt
GATE    := $(BUILD)/adc_time_merge_synth.v

.PHONY: all sim synth clean help

all: sim synth

$(BUILD):
	mkdir -p $(BUILD)

sim: $(SIM_VVP)
	$(VVP) $(SIM_VVP) 2>&1 | tee $(CONSOLE)
	grep -q "RESULT: PASS" $(CONSOLE)

$(SIM_VVP): $(RTL) $(TB) | $(BUILD)
	$(IVERILOG) -g2012 -Wall -o $@ $(RTL) $(TB)

synth: $(GATE)
	@echo "Yosys synthesis log: $(BUILD)/yosys_synth.log"

$(GATE): $(RTL) synth/synth_yosys.ys | $(BUILD)
	$(YOSYS) synth/synth_yosys.ys > $(BUILD)/yosys_synth.log 2>&1
	! grep -q '\$$_LATCH' $@

clean:
	rm -rf $(BUILD)

help:
	@echo "Targets: make sim | make synth | make clean"
