# cocotb Makefile. Usage:
#   make                 # run all tests with Verilator (assertions on)
#   make WAVES=1         # also dump waves to dump.fst (open with GTKWave)
#   make COV=1           # also collect Verilator line/toggle coverage
#   make TESTCASE=test_tx_random   # run one test

SIM ?= verilator
TOPLEVEL_LANG = verilog
RTL = $(PWD)/../rtl

VERILOG_SOURCES = $(RTL)/axil_slave.sv $(RTL)/sync_fifo.sv $(RTL)/uart_tx.sv \
                  $(RTL)/uart_rx.sv $(RTL)/axil_uart.sv $(RTL)/axil_uart_sva.sv

TOPLEVEL = axil_uart
MODULE   = test_axil_uart

EXTRA_ARGS += --assert -Wno-fatal -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME -Wno-UNUSEDPARAM

ifeq ($(WAVES),1)
EXTRA_ARGS += --trace-fst --trace-structs
SIM_ARGS += --trace
endif

ifeq ($(COV),1)
EXTRA_ARGS += --coverage-line --coverage-toggle
endif

include $(shell cocotb-config --makefiles)/Makefile.sim
