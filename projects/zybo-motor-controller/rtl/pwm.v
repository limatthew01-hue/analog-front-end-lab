`timescale 1ns/1ps
// Frame-latched duty; disabling bypasses the latch and immediately forces coast.
// Uses single compile-time Q21 reciprocal multiplication instead of chaining
// two 64-bit multipliers, exact across 0..1000 for PERIOD up to 8191.
module pwm #(
    parameter integer PERIOD = 6250
)(input wire clk, reset, enable,
  input wire [9:0] duty_permille,
  output wire out);
    localparam [27:0] K_PWM_Q21 = ((64'd1 * PERIOD << 21) + 64'd999) / 64'd1000;
    reg [31:0] phase = 0;
    reg [31:0] high_cycles = 0;
    wire [10:0] limited = duty_permille > 1000 ? 11'd1000 : {1'b0, duty_permille};
    wire [38:0] scaled_product = limited * K_PWM_Q21;
    always @(posedge clk) begin
        if (reset || !enable) begin
            phase <= PERIOD-1;
            high_cycles <= 0;
        end else if (phase == PERIOD-1) begin
            phase <= 0;
            high_cycles <= {14'd0, scaled_product[38:21]};
        end else phase <= phase + 1;
    end
    assign out = !reset && enable && (phase < high_cycles);
endmodule
