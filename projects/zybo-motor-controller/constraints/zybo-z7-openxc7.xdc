# Zybo Z7 Rev. B, Z7-20 / Z7-10 openXC7 (nextpnr-xilinx) XDC constraints.
set_property -dict {PACKAGE_PIN K17 IOSTANDARD LVCMOS33} [get_ports sysclk]
create_clock -name sysclk -period 8.000 [get_ports sysclk]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports btn_reset]
set_property -dict {PACKAGE_PIN G15 IOSTANDARD LVCMOS33} [get_ports arm_switch]
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN G14 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS33} [get_ports {led[3]}]

# JE physical pins 1,2,3,4,7,9,10.
set_property -dict {PACKAGE_PIN V12 IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW} [get_ports motor_in1]
set_property -dict {PACKAGE_PIN W16 IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW} [get_ports motor_in2]
set_property -dict {PACKAGE_PIN J15 IOSTANDARD LVCMOS33} [get_ports encoder_a]
set_property -dict {PACKAGE_PIN H15 IOSTANDARD LVCMOS33} [get_ports encoder_b]
set_property -dict {PACKAGE_PIN V13 IOSTANDARD LVCMOS33} [get_ports driver_fault_n]
set_property -dict {PACKAGE_PIN T17 IOSTANDARD LVCMOS33 PULLUP true} [get_ports uart_rx_pin]
set_property -dict {PACKAGE_PIN Y17 IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW} [get_ports uart_tx_pin]

create_clock -name jtag_tck -period 100.000 [get_nets u_jtag.bscan_tck]
set_clock_groups -asynchronous -group [get_clocks sysclk] -group [get_clocks jtag_tck]
