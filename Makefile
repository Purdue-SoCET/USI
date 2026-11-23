# ==============================================================================
# Usage Instructions:
#	make help					-view this menu
#	make sim <module name>		-run testbench simulation
#	make wave <module name>		-run testbench simulation and open waveform
#	make uart-smoke			    -run standalone UART integration tests (Verilator)
#	make i2c-smoke			    -run I2C with real shared datapath (Verilator)
#	make clean					-remove simulation files
# ==============================================================================

ARGS := $(wordlist 2,$(words $(MAKECMDGOALS)),$(MAKECMDGOALS))

$(eval $(ARGS):;@:)

.DEFAULT_GOAL := help

.PHONY: help

help:
	@awk 'NF==0{exit} /^#/{sub(/^# ?/,""); print}' Makefile | expand -t 4

sim:
	@fusesoc --cores-root . run --target sim_$(ARGS) socet:aft:USI:0.1.0

wave:
	@fusesoc --cores-root . run --target sim_$(ARGS) socet:aft:USI:0.1.0
	@gtkwave build/socet_aft_USI_0.1.0/sim_$(ARGS)-verilator/waveform.fst waves/$(ARGS).gtkw

UART_BUILD_DIR ?= build/usi_uart
I2C_BUILD_DIR ?= build/usi_i2c

.PHONY: i2c-smoke
i2c-smoke:
	verilator --binary --timing --assert -Wno-TIMESCALEMOD -Wno-CASEINCOMPLETE --top-module usi_i2c_tb --Mdir $(I2C_BUILD_DIR) -f testbench/usi_i2c.f
	$(I2C_BUILD_DIR)/Vusi_i2c_tb

.PHONY: uart-smoke
uart-smoke:
	verilator --binary --timing --assert --no-sched-zero-delay -Wno-TIMESCALEMOD --top-module usi_uart_tb --Mdir $(UART_BUILD_DIR) -f testbench/usi_uart.f
	$(UART_BUILD_DIR)/Vusi_uart_tb

clean:
	@rm -rf obj_dir/ build/
