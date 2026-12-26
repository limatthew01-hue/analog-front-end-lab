IVERILOG ?= iverilog
VVP ?= vvp
RTL := rtl/counter_ce.v rtl/pwm_led.v rtl/switch_led.v rtl/jtag_reg_bridge.v rtl/zybo_demo.v

.PHONY: sim sim_jtag clean
sim:
	mkdir -p build
	$(IVERILOG) -g2012 -Wall -s tb_zybo -s tb_jtag_drv -o build/tb_zybo $(RTL) sim/sim_bscane2.v sim/tb_zybo.v
	$(VVP) build/tb_zybo | tee build/simulation.log
	grep -q "ALL CHECKS PASSED" build/simulation.log

sim_jtag:
	mkdir -p build
	$(IVERILOG) -g2012 -Wall -s tb_zybo_jtag -s tb_jtag_drv -o build/tb_zybo_jtag $(RTL) sim/sim_bscane2.v sim/tb_zybo_jtag.v
	$(VVP) build/tb_zybo_jtag | tee build/simulation_jtag.log
	grep -q "PASS JTAG virtual override" build/simulation_jtag.log

clean:
	rm -rf build
