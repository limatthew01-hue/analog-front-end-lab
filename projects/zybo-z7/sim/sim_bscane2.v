`timescale 1ns/1ps
// Simulation-only behavioral model of Xilinx BSCANE2 (never include in synth sources).
module tb_jtag_drv;
    reg bscan_capture = 0;
    reg bscan_reset   = 0;
    reg bscan_runtest = 1;
    reg bscan_sel     = 0;
    reg bscan_shift   = 0;
    reg bscan_tck     = 0;
    reg bscan_tdi     = 0;
    reg bscan_tms     = 0;
    reg bscan_update  = 0;
    reg bscan_tdo     = 0;
endmodule

module BSCANE2 #(
    parameter DISABLE_JTAG = "FALSE",
    parameter integer JTAG_CHAIN = 1
) (
    output wire CAPTURE,
    output wire DRCK,
    output wire RESET,
    output wire RUNTEST,
    output wire SEL,
    output wire SHIFT,
    output wire TCK,
    output wire TDI,
    input  wire TDO,
    output wire TMS,
    output wire UPDATE
);
    assign CAPTURE = tb_jtag_drv.bscan_capture;
    assign RESET   = tb_jtag_drv.bscan_reset;
    assign RUNTEST = tb_jtag_drv.bscan_runtest;
    assign SEL     = tb_jtag_drv.bscan_sel;
    assign SHIFT   = tb_jtag_drv.bscan_shift;
    assign TCK     = tb_jtag_drv.bscan_tck;
    assign TDI     = tb_jtag_drv.bscan_tdi;
    assign TMS     = tb_jtag_drv.bscan_tms;
    assign UPDATE  = tb_jtag_drv.bscan_update;
    assign DRCK    = SEL && (CAPTURE || SHIFT) ? TCK : 1'b1;
    always @* tb_jtag_drv.bscan_tdo = TDO;
endmodule
