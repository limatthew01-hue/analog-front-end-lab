`timescale 1ns/1ps
`default_nettype none

// Synthesizable fixed-point Hardware-In-the-Loop (HIL) motor & quadrature
// encoder emulator for closed-loop validation on Zybo Z7 when no physical
// motor/driver is connected. Models first-order plant:
//   no_load = 720 RPM, tau = 0.12 s, dt = 1/8192 * 0.12 s ~= 14.648 us.
// 3-cycle tick pipeline (tick_div==0 -> diff_q16_r, ==1 -> delta_q16_r, ==PLANT_DIV-1 -> update)
// decouples subtractor, small-step detector, and accumulator so 125 MHz closes easily.
module hil_motor_plant #(
    parameter integer CLK_HZ = 125000000
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        enable,
    input  wire        pwm_in,
    input  wire [8:0]  load_rpm,
    output reg         enc_a = 1'b0,
    output reg         enc_b = 1'b0,
    output reg  signed [15:0] plant_rpm_x10 = 16'sd0
);
    localparam integer PLANT_DIV = (CLK_HZ >= 1000000) ? (CLK_HZ / 68267) : 3;
    localparam [63:0] K_POS_NUM = (64'd358331 * PLANT_DIV) << 24;
    localparam [63:0] K_POS_DEN = 64'd60000 * CLK_HZ;
    localparam [31:0] K_POS     = K_POS_NUM / K_POS_DEN;

    reg [15:0] tick_div = 16'd0;
    reg        pwm_r = 1'b0;
    reg signed [27:0] eq_on_q16   = 28'sd0;
    reg signed [27:0] diff_q16_r  = 28'sd0;
    reg signed [27:0] delta_q16_r = 28'sd0;
    reg signed [27:0] rpm_q16     = 28'sd0;
    reg [31:0] pos_inc_r = 32'd0;
    reg [31:0] pos_frac  = 32'd0;
    reg [1:0]  quad_idx  = 2'd0;

    wire signed [27:0] step_q16 = diff_q16_r >>> 13;
    wire signed [27:0] delta_q16_w =
        (diff_q16_r[27:13] == 15'd0)
        ? ((diff_q16_r[12:0] != 13'd0) ? 28'sd1 : 28'sd0)
        : step_q16;
    wire signed [27:0] next_rpm_q16 = rpm_q16 + delta_q16_r;

    wire [19:0] rpm_q8 = rpm_q16[27:8];
    wire [47:0] pos_inc_next = {28'd0, rpm_q8} * {16'd0, K_POS};
    wire [32:0] pos_sum = {1'b0, pos_frac} + {1'b0, pos_inc_r};
    wire signed [47:0] rpm_x10_wide = $signed({{4{rpm_q16[27]}}, rpm_q16}) * 48'sd10;

    always @(posedge clk) begin
        if (reset || !enable) begin
            tick_div      <= 16'd0;
            pwm_r         <= 1'b0;
            eq_on_q16     <= 28'sd0;
            diff_q16_r    <= 28'sd0;
            delta_q16_r   <= 28'sd0;
            rpm_q16       <= 28'sd0;
            pos_inc_r     <= 32'd0;
            pos_frac      <= 32'd0;
            quad_idx      <= 2'd0;
            enc_a         <= 1'b0;
            enc_b         <= 1'b0;
            plant_rpm_x10 <= 16'sd0;
        end else begin
            pwm_r         <= pwm_in;
            eq_on_q16     <= $signed({2'd0, (10'd720 - {1'b0, load_rpm}), 16'd0});
            plant_rpm_x10 <= rpm_x10_wide[31:16];

            if (tick_div == 16'd0) begin
                diff_q16_r <= (pwm_r ? eq_on_q16 : 28'sd0) - rpm_q16;
                pos_inc_r  <= pos_inc_next[31:0];
            end else if (tick_div == 16'd1) begin
                delta_q16_r <= delta_q16_w;
            end

            if (tick_div >= PLANT_DIV - 1) begin
                tick_div <= 16'd0;
                rpm_q16  <= next_rpm_q16[27] ? 28'sd0 : next_rpm_q16;
                pos_frac <= pos_sum[31:0];
                if (pos_sum[32]) begin
                    quad_idx <= quad_idx + 2'd1;
                    case (quad_idx + 2'd1)
                        2'd0: {enc_a, enc_b} <= 2'b00;
                        2'd1: {enc_a, enc_b} <= 2'b01;
                        2'd2: {enc_a, enc_b} <= 2'b11;
                        2'd3: {enc_a, enc_b} <= 2'b10;
                    endcase
                end
            end else begin
                tick_div <= tick_div + 16'd1;
            end
        end
    end
endmodule
`default_nettype wire
