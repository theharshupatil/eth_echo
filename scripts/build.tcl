# Vivado non-project build for eth_echo (KC705, XC7K325T-2FFG900)
# usage (from the eth_echo folder):  vivado -mode batch -source scripts/build.tcl
set out build_vivado
file mkdir $out
read_verilog [glob rtl/*.v]
read_xdc constr/kc705_echo.xdc
synth_design -top echo_top -part xc7k325tffg900-2
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/util.rpt
write_bitstream -force $out/echo_top.bit
puts "\n>>> Check $out/timing.rpt : WNS and WHS must be >= 0 <<<"
