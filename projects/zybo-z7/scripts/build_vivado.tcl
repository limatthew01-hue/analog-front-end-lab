# Run from project root (`projects/zybo-z7`):
#   vivado -mode batch -source scripts/build_vivado.tcl -tclargs xc7z020clg400-1
set part xc7z020clg400-1
if {$argc > 0} {set part [lindex $argv 0]}
if {$part ni {xc7z020clg400-1 xc7z010clg400-1}} {error "Unsupported part $part for Zybo Z7"}
set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file join $root build vivado]
file mkdir $out
create_project -in_memory -part $part
read_verilog [glob [file join $root rtl *.v]]
read_xdc [file join $root constraints zybo-z7.xdc]
synth_design -top zybo_demo -part $part
opt_design
place_design
phys_opt_design
route_design
report_utilization -file [file join $out utilization.rpt]
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $out timing.rpt]
report_power -file [file join $out power.rpt]
report_drc -file [file join $out drc.rpt]
report_cdc -file [file join $out cdc.rpt]
report_route_status -file [file join $out routing.rpt]
foreach delay {max min} {
    set paths [get_timing_paths -delay_type $delay -max_paths 1]
    if {[llength $paths] == 0 || [get_property SLACK $paths] < 0} {
        error "125 MHz $delay timing not met: inspect $out/timing.rpt"
    }
}
write_checkpoint -force [file join $out zybo_demo_routed.dcp]
write_bitstream -force [file join $out zybo_demo.bit]
puts "Built [file join $out zybo_demo.bit]. Inspect reports in $out before programming."
