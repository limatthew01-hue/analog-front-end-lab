`timescale 1ns/1ps
// Error is in 0.1 RPM. Gains use Q8 duty-per-RPM units.
// KI_STEP_Q8 includes Ts; retune if CONTROL_HZ changes.
// Distributes (target*10 - measured) * gain so DSP/shift multiplies run in
// parallel without waiting for target*10 - measured carry chains.
module pi_controller #(
    parameter integer KP_Q8 = 256,
    parameter integer KI_STEP_Q8 = 24,
    parameter integer MAX_DUTY = 900
)(input wire clk, reset, tick, enable,
  input wire [15:0] target_rpm,
  input wire signed [15:0] measured_rpm_x10,
  output reg [9:0] duty_permille = 0);
    localparam signed [25:0] SAT_LIM_U      = MAX_DUTY * 2560;
    localparam signed [25:0] KP_PLUS_KI     = KP_Q8 + KI_STEP_Q8;
    localparam signed [25:0] KP_PLUS_KI_X10 = (KP_Q8 + KI_STEP_Q8) * 10;
    localparam [15:0] RECIP_5_Q16 = 16'd13108;

    reg signed [25:0] integral = 0;

    wire signed [25:0] meas_ext  = $signed({{10{measured_rpm_x10[15]}}, measured_rpm_x10});
    wire signed [25:0] tgt_ext   = $signed({10'd0, target_rpm});
    wire signed [19:0] target_x10 = $signed({1'b0, target_rpm, 3'b0}) + $signed({3'b0, target_rpm, 1'b0});
    wire signed [19:0] error_x10  = target_x10 - $signed({{4{measured_rpm_x10[15]}}, measured_rpm_x10});

    // Compute (integral - measured*gain) and shifted target terms in parallel so
    // saturation comparisons finish alongside candidate_u instead of serially.
    wire signed [25:0] p_meas_sub  = integral - (meas_ext * KP_PLUS_KI);
    wire signed [25:0] t_u_term    = tgt_ext * KP_PLUS_KI_X10;
    wire signed [25:0] t_u_ge_sat  = t_u_term - SAT_LIM_U;
    wire signed [25:0] t_u_gt_sat  = t_u_term - (SAT_LIM_U + 26'sd1);
    wire signed [25:0] candidate_u = p_meas_sub + t_u_term;
    wire signed [25:0] sat_ge_diff = p_meas_sub + t_u_ge_sat;
    wire signed [25:0] sat_gt_diff = p_meas_sub + t_u_gt_sat;

    wire signed [25:0] i_term      = error_x10 * $signed(KI_STEP_Q8[15:0]);
    wire signed [25:0] candidate_i = integral + i_term;

    wire err_pos = (target_x10 > $signed({{4{measured_rpm_x10[15]}}, measured_rpm_x10}));
    wire err_neg = (target_x10 < $signed({{4{measured_rpm_x10[15]}}, measured_rpm_x10}));
    wire hold_integral = (!sat_gt_diff[25] && err_pos) ||
                         (candidate_u[25] && err_neg);
    wire signed [25:0] chosen_i = hold_integral ? integral : candidate_i;

    wire [13:0] u_scaled = candidate_u[22:9];
    wire [29:0] div5_prod = u_scaled * RECIP_5_Q16;
    wire [13:0] output_pos = div5_prod[29:16];

    always @(posedge clk) begin
        if (reset || !enable || target_rpm == 0) begin
            integral <= 0;
            duty_permille <= 0;
        end else if (tick) begin
            integral <= chosen_i;
            if (candidate_u[25]) duty_permille <= 0;
            else if (!sat_ge_diff[25]) duty_permille <= MAX_DUTY;
            else duty_permille <= output_pos[9:0];
        end
    end
endmodule
