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

    wire por_rst = |startup;

    // JTAG USER1 control & telemetry interface (virtual stimulus + hardware BIST)
    reg  [31:0] ctrl_reg = 32'd0;
    wire        bus_wr_en, bus_rd_en;
    wire [6:0]  bus_addr;
    wire [31:0] bus_wdata;
    reg  [31:0] bus_rdata = 32'd0;

    wire override_en = ctrl_reg[7];
    wire [3:0] sw_eff  = override_en ? ctrl_reg[3:0] : sw_sync;
    wire [2:0] btn_eff = override_en ? ctrl_reg[6:4] : btn_sync;

    wire rst = por_rst | btn_eff[0];
    wire [1:0] mode = btn_eff[2:1];
    wire [3:0] mirror_led, count;
    wire pwm;

    switch_led mirror (.sw(sw_eff), .led(mirror_led));
    counter_ce #(.TICK_CYCLES(TICK_CYCLES)) counter (
        .clk(sysclk), .rst(rst), .enable(mode == 2'b01), .count(count)
    );
    pwm_led dimmer (.clk(sysclk), .rst(rst), .level(sw_eff), .pwm(pwm));

    always @* begin
        if (rst) led = 4'b0000;
        else case (mode)
            2'b00: led = mirror_led;
            2'b01: led = count;
            2'b10: led = {4{pwm}};
            default: led = 4'b0000;
        endcase
    end

    // Cycle-locked 256-clock PWM frame monitor for hardware verification
    reg [7:0]  mon_phase        = 8'd0;
    reg [8:0]  pwm_high_acc     = 9'd0;
    reg [8:0]  pwm_high_latched = 9'd0;
    reg [22:0] pwm_frames       = 23'd0;

    always @(posedge sysclk) begin
        if (rst) begin
            mon_phase        <= 8'd0;
            pwm_high_acc     <= 9'd0;
            pwm_high_latched <= 9'd0;
            pwm_frames       <= 23'd0;
        end else begin
            mon_phase <= mon_phase + 8'd1;
            if (mon_phase == 8'd255) begin
                pwm_high_latched <= pwm_high_acc + {8'd0, pwm};
                pwm_high_acc     <= 9'd0;
                pwm_frames       <= pwm_frames + 23'd1;
            end else begin
                pwm_high_acc <= pwm_high_acc + {8'd0, pwm};
            end
        end
    end

    // On-chip hardware Built-In Self-Test (BIST) covering switch, counter, and PWM
    reg        bist_rst       = 1'b1;
    reg        bist_cnt_en    = 1'b0;
    reg  [3:0] bist_sw_in     = 4'd0;
    reg  [3:0] bist_pwm_lvl   = 4'd0;
    wire [3:0] bist_sw_out;
    wire [3:0] bist_cnt_out;
    wire       bist_pwm_out;

    switch_led u_bist_sw (.sw(bist_sw_in), .led(bist_sw_out));
    counter_ce #(.TICK_CYCLES(4)) u_bist_cnt (
        .clk(sysclk), .rst(bist_rst), .enable(bist_cnt_en), .count(bist_cnt_out)
    );
    pwm_led u_bist_pwm (.clk(sysclk), .rst(bist_rst), .level(bist_pwm_lvl), .pwm(bist_pwm_out));

    localparam [2:0] B_IDLE   = 3'd0,
                     B_SW     = 3'd1,
                     B_CNT    = 3'd2,
                     B_PWM_R  = 3'd3,
                     B_PWM_W  = 3'd4,
                     B_PWM_M  = 3'd5,
                     B_DONE   = 3'd6;

    reg [2:0]  bist_state     = B_IDLE;
    reg [9:0]  bist_step      = 10'd0;
    reg [8:0]  bist_pwm_hi    = 9'd0;
    reg [3:0]  bist_pwm_idx   = 4'd0;
    reg        bist_done      = 1'b0;
    reg        bist_pass      = 1'b0;
    reg        bist_fail      = 1'b0;
    reg [15:0] bist_checks    = 16'd0;
    reg [31:0] bist_crc       = 32'hFFFFFFFF;
    reg        bist_auto_ran  = 1'b0;
    reg        bist_trig      = 1'b0;

    function [31:0] lfsr_step;
        input [31:0] acc;
        input [31:0] val;
        begin
            lfsr_step = {acc[30:0], 1'b0} ^ (acc[31] ? 32'h04C11DB7 : 32'd0) ^ val;
        end
    endfunction

    wire [8:0] expected_bist_pwm = (bist_pwm_idx == 4'd15) ? 9'd256 : {1'b0, bist_pwm_idx, 4'b0000};
    wire [3:0] expected_bist_cnt = (bist_step[7:0] < 8'd64) ? ((bist_step[5:2] + 4'd0) & 4'hF) : 4'd15;

    always @(posedge sysclk) begin
        if (por_rst) begin
            bist_state    <= B_IDLE;
            bist_rst      <= 1'b1;
            bist_cnt_en   <= 1'b0;
            bist_sw_in    <= 4'd0;
            bist_pwm_lvl  <= 4'd0;
            bist_step     <= 10'd0;
            bist_pwm_hi   <= 9'd0;
            bist_pwm_idx  <= 4'd0;
            bist_done     <= 1'b0;
            bist_pass     <= 1'b0;
            bist_fail     <= 1'b0;
            bist_checks   <= 16'd0;
            bist_crc      <= 32'hFFFFFFFF;
            bist_auto_ran <= 1'b0;
        end else begin
            case (bist_state)
                B_IDLE: begin
                    bist_rst    <= 1'b1;
                    bist_cnt_en <= 1'b0;
                    if (!bist_auto_ran || bist_trig) begin
                        bist_auto_ran <= 1'b1;
                        bist_done     <= 1'b0;
                        bist_pass     <= 1'b0;
                        bist_fail     <= 1'b0;
                        bist_checks   <= 16'd0;
                        bist_crc      <= 32'hFFFFFFFF;
                        bist_sw_in    <= 4'd0;
                        bist_step     <= 10'd0;
                        bist_state    <= B_SW;
                    end
                end

                B_SW: begin
                    bist_crc <= lfsr_step(bist_crc, {28'd0, bist_sw_out});
                    if (bist_sw_out !== bist_sw_in)
                        bist_fail <= 1'b1;
                    else
                        bist_checks <= bist_checks + 16'd1;

                    if (bist_sw_in == 4'd15) begin
                        bist_rst    <= 1'b1;
                        bist_cnt_en <= 1'b0;
                        bist_step   <= 10'd0;
                        bist_state  <= B_CNT;
                    end else begin
                        bist_sw_in <= bist_sw_in + 4'd1;
                    end
                end

                B_CNT: begin
                    if (bist_step == 10'd0) begin
                        bist_rst    <= 1'b0;
                        bist_cnt_en <= 1'b1;
                        bist_step   <= 10'd1;
                    end else if (bist_step <= 10'd64) begin
                        // Check counter value before the edge that advances step
                        bist_crc <= lfsr_step(bist_crc, {28'd0, bist_cnt_out});
                        if (bist_cnt_out !== ((bist_step - 10'd1) >> 2) % 16)
                            bist_fail <= 1'b1;
                        else
                            bist_checks <= bist_checks + 16'd1;
                        if (bist_step == 10'd64)
                            bist_cnt_en <= 1'b0;
                        bist_step <= bist_step + 10'd1;
                    end else if (bist_step <= 10'd68) begin
                        // Disabled counter holds 0 after wrapping 15 -> 0 at cycle 64
                        bist_crc <= lfsr_step(bist_crc, {28'd0, bist_cnt_out});
                        if (bist_cnt_out !== 4'd0)
                            bist_fail <= 1'b1;
                        else
                            bist_checks <= bist_checks + 16'd1;
                        bist_step <= bist_step + 10'd1;
                    end else begin
                        bist_pwm_idx <= 4'd0;
                        bist_state   <= B_PWM_R;
                    end
                end

                B_PWM_R: begin
                    bist_rst     <= 1'b1;
                    bist_pwm_lvl <= bist_pwm_idx;
                    bist_step    <= 10'd0;
                    bist_pwm_hi  <= 9'd0;
                    bist_state   <= B_PWM_W;
                end

                B_PWM_W: begin
                    bist_rst <= 1'b0;
                    if (bist_step == 10'd256) begin
                        bist_step  <= 10'd0;
                        bist_state <= B_PWM_M;
                    end else begin
                        bist_step <= bist_step + 10'd1;
                    end
                end

                B_PWM_M: begin
                    bist_pwm_hi <= bist_pwm_hi + {8'd0, bist_pwm_out};
                    if (bist_step == 10'd255) begin
                        bist_crc <= lfsr_step(bist_crc, {23'd0, bist_pwm_hi + {8'd0, bist_pwm_out}});
                        if ((bist_pwm_hi + {8'd0, bist_pwm_out}) !== expected_bist_pwm)
                            bist_fail <= 1'b1;
                        else
                            bist_checks <= bist_checks + 16'd1;

                        if (bist_pwm_idx == 4'd15) begin
                            bist_state <= B_DONE;
                        end else begin
                            bist_pwm_idx <= bist_pwm_idx + 4'd1;
                            bist_state   <= B_PWM_R;
                        end
                    end else begin
                        bist_step <= bist_step + 10'd1;
                    end
                end

                B_DONE: begin
                    bist_done  <= 1'b1;
                    bist_pass  <= !bist_fail;
                    bist_rst   <= 1'b1;
                    if (bist_trig)
                        bist_state <= B_IDLE;
                end

                default: bist_state <= B_IDLE;
            endcase
        end
    end

    wire [31:0] board_status_word = {
        5'b0, btn_sync, sw_sync,
        override_en, pwm, mode,
        led, count, rst, btn_eff, sw_eff
    };

    always @(posedge sysclk) begin
        bist_trig <= 1'b0;
        if (por_rst) begin
            ctrl_reg  <= 32'd0;
            bus_rdata <= 32'd0;
        end else begin
            if (bus_wr_en && bus_addr == 7'h08) begin
                ctrl_reg  <= {24'd0, bus_wdata[7:0]};
                bist_trig <= bus_wdata[8];
            end
            if (bus_rd_en || bus_wr_en) begin
                case (bus_addr)
                    7'h08:   bus_rdata <= (bus_wr_en) ? {24'd0, bus_wdata[7:0]} : ctrl_reg;
                    7'h09:   bus_rdata <= {pwm_frames, pwm_high_latched};
                    7'h0A:   bus_rdata <= board_status_word;
                    7'h0B:   bus_rdata <= {13'd0, bist_checks, bist_fail, bist_pass, bist_done};
                    7'h0C:   bus_rdata <= bist_crc;
                    7'h0D:   bus_rdata <= TICK_CYCLES;
                    default: bus_rdata <= 32'd0;
                endcase
            end
        end
    end

    jtag_reg_bridge #(
        .FW_ID(32'h5A594231),      // "ZYB1"
        .FW_VERSION(32'h00010000)
    ) u_jtag (
        .clk(sysclk),
        .rst(por_rst),
        .board_status(board_status_word),
        .bus_wr_en(bus_wr_en),
        .bus_rd_en(bus_rd_en),
        .bus_addr(bus_addr),
        .bus_wdata(bus_wdata),
        .bus_rdata(bus_rdata)
    );
endmodule
`default_nettype wire
