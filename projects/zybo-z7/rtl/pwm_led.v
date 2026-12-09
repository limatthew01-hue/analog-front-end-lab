`timescale 1ns/1ps
`default_nettype none
// 256-clock frame: level 0 = off, 1..14 = level/16, 15 = fully on.
// Capture a new level only at a frame boundary to avoid a partial pulse.
module pwm_led (
    input  wire       clk,
    input  wire       rst,
    input  wire [3:0] level,
    output wire       pwm
);
    reg [7:0] phase = 0;
    reg [8:0] active_ticks = 0;

    always @(posedge clk) begin
        if (rst) begin
            phase <= 0;
            active_ticks <= 0;
        end else begin
            phase <= phase + 1'b1;
            if (&phase)
                active_ticks <= (level == 4'd15) ? 9'd256 : {1'b0, level, 4'b0000};
        end
    end

    assign pwm = !rst && ({1'b0, phase} < active_ticks);
endmodule
`default_nettype wire
