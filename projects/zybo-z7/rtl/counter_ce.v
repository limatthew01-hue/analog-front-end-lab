`timescale 1ns/1ps
`default_nettype none
// One clock domain. The divider produces an enable, not another clock.
// TICK_CYCLES must be >= 1. At 125 MHz, 31_250_000 gives 4 counts/s.
module counter_ce #(
    parameter integer TICK_CYCLES = 31_250_000
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       enable,
    output reg  [3:0] count = 4'b0000
);
    localparam integer DIV_WIDTH = (TICK_CYCLES <= 1) ? 1 : $clog2(TICK_CYCLES);
    reg [DIV_WIDTH-1:0] divider = 0;

    always @(posedge clk) begin
        if (rst) begin
            divider <= 0;
            count <= 0;
        end else if (!enable) begin
            divider <= 0; // Returning to counter mode starts a full interval.
        end else if (divider == TICK_CYCLES - 1) begin
            divider <= 0;
            count <= count + 1'b1;
        end else begin
            divider <= divider + 1'b1;
        end
    end
endmodule
`default_nettype wire
