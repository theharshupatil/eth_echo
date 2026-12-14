.PHONY: test lint waves build clean
test:        ## run all cocotb tests (Icarus)
	cd sim && python3 -m pytest -q test_all.py
lint:        ## Verilator lint of the full design
	verilator --lint-only -Wall -Isim/stubs rtl/*.v sim/stubs/IBUFDS.v --top-module echo_top
waves:       ## tests + waveforms in sim/sim_build/
	cd sim && WAVES=1 python3 -m pytest -q test_all.py
build:       ## Vivado bitstream for the KC705
	vivado -mode batch -source scripts/build.tcl
clean:
	rm -rf sim/sim_build sim/__pycache__ sim/tests/__pycache__ build_vivado .Xil *.jou *.log
