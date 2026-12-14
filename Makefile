.PHONY: test lint waves build clean

# Verilator >= 5.03x warns PROCASSINIT on regs with an initial value that are also
# written in always blocks. Here that is the intended FPGA power-on reset, so waive
# it -- but only if this Verilator knows the warning (older versions error on it).
LINT_WAIVE := $(shell verilator -Wno-PROCASSINIT --version >/dev/null 2>&1 && echo -Wno-PROCASSINIT)

test:        ## run all cocotb tests (Icarus)
	cd sim && python3 -m pytest -q test_all.py
lint:        ## Verilator lint of the full design
	verilator --lint-only -Wall $(LINT_WAIVE) -Isim/stubs rtl/*.v sim/stubs/IBUFDS.v --top-module echo_top
waves:       ## tests + waveforms in sim/sim_build/
	cd sim && WAVES=1 python3 -m pytest -q test_all.py
build:       ## Vivado bitstream for the KC705
	vivado -mode batch -source scripts/build.tcl
clean:
	rm -rf sim/sim_build sim/__pycache__ sim/tests/__pycache__ build_vivado .Xil *.jou *.log
