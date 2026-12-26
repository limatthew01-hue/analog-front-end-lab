# Zybo Z7 Rev. B, Z7-20 / Z7-10. Pin mapping from Digilent's master XDC.
# Source: https://github.com/Digilent/digilent-xdc/blob/master/Zybo-Z7-Master.xdc
# See DIGILENT_LICENSE.txt for the upstream MIT license.
set_property -dict {PACKAGE_PIN K17 IOSTANDARD LVCMOS33} [get_ports sysclk]
create_clock -name sysclk -period 8.000 [get_ports sysclk]

set_property -dict {PACKAGE_PIN G15 IOSTANDARD LVCMOS33} [get_ports {sw[0]}]
set_property -dict {PACKAGE_PIN P15 IOSTANDARD LVCMOS33} [get_ports {sw[1]}]
set_property -dict {PACKAGE_PIN W13 IOSTANDARD LVCMOS33} [get_ports {sw[2]}]
set_property -dict {PACKAGE_PIN T16 IOSTANDARD LVCMOS33} [get_ports {sw[3]}]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports {btn[0]}]
set_property -dict {PACKAGE_PIN P16 IOSTANDARD LVCMOS33} [get_ports {btn[1]}]
set_property -dict {PACKAGE_PIN K19 IOSTANDARD LVCMOS33} [get_ports {btn[2]}]
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN G14 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS33} [get_ports {led[3]}]

# Board switches/buttons are asynchronous. Exclude only their path to stage 1.
# Stage 1 -> stage 2 remains timed by sysclk. ASYNC_REG is set in the RTL.
set_false_path -from [get_ports {sw[*] btn[*]}] -to [get_pins -hier -filter {NAME =~ *sw_meta_reg*/D || NAME =~ *btn_meta_reg*/D}]

# Constrain BSCANE2 JTAG TCK asynchronously relative to 125 MHz sysclk.
create_clock -name jtag_tck -period 100.000 [get_nets u_jtag/bscan_tck]
set_clock_groups -asynchronous -group [get_clocks sysclk] -group [get_clocks jtag_tck]
