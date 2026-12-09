`timescale 1ns/1ps
`default_nettype none
module zybo_demo #(
    parameter integer TICK_CYCLES = 31_250_000
) (
    input  wire       sysclk,
    input  wire [3:0] sw,
    input  wire [2:0] btn,
    output reg  [3:0] led
);
    // AMD/Xilinx FPGA register INIT values establish a brief startup reset.
    reg [3:0] startup = 4'b1111;
    (* ASYNC_REG = "TRUE" *) reg [3:0] sw_meta = 0, sw_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] btn_meta = 0, btn_sync = 0;

    always @(posedge sysclk) begin
        startup <= {startup[2:0], 1'b0};
        sw_meta <= sw;
        sw_sync <= sw_meta;
        btn_meta <= btn;
        btn_sync <= btn_meta;
    end

    wire rst = (|startup) | btn_sync[0];
    wire [1:0] mode = btn_sync[2:1];
    wire [3:0] mirror_led, count;
    wire pwm;

    switch_led mirror (.sw(sw_sync), .led(mirror_led));
    counter_ce #(.TICK_CYCLES(TICK_CYCLES)) counter (
        .clk(sysclk), .rst(rst), .enable(mode == 2'b01), .count(count)
    );
    pwm_led dimmer (.clk(sysclk), .rst(rst), .level(sw_sync), .pwm(pwm));

    always @* begin
        if (rst) led = 4'b0000;
        else case (mode)
            2'b00: led = mirror_led;
            2'b01: led = count;
            2'b10: led = {4{pwm}};
            default: led = 4'b0000;
        endcase
    end
endmodule
`default_nettype wire
