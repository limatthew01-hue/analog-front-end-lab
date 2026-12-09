`timescale 1ns/1ps
`default_nettype none
// Combinational baseline: each switch controls one LED.
module switch_led (
    input  wire [3:0] sw,
    output wire [3:0] led
);
    assign led = sw;
endmodule
`default_nettype wire
