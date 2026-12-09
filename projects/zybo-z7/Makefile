IVERILOG ?= iverilog
VVP ?= vvp
RTL := $(wildcard rtl/*.v)

.PHONY: sim clean
sim:
	mkdir -p build
	$(IVERILOG) -g2012 -Wall -s tb_zybo -o build/tb_zybo $(RTL) sim/tb_zybo.v
	$(VVP) build/tb_zybo | tee build/simulation.log
	grep -q "ALL CHECKS PASSED" build/simulation.log

clean:
	rm -rf build
