`timescale 1ns/1ps
module motor_top #(
    parameter integer CLK_HZ = 125000000,
    parameter integer BAUD = 115200,
    parameter integer PWM_HZ = 20000,
    parameter integer CPR_MILLI = 358331,
    parameter integer ENCODER_INVERT = 0
)(
    input wire sysclk, btn_reset, arm_switch,
    input wire encoder_a, encoder_b, driver_fault_n, uart_rx_pin,
    output wire motor_in1, motor_in2, uart_tx_pin,
    output wire [3:0] led);
    // Power-on hold, then synchronous release; registered reset replicas cut routing fanout.
    reg [7:0] por = 0;
    reg por_reset_r = 1'b1;
    (* keep = "true" *) reg reset_r = 1'b1;
    (* keep = "true" *) reg reset_hil_r = 1'b1;
    (* ASYNC_REG = "TRUE" *) reg [2:0] io_meta = 0, io_sync = 0;
    always @(posedge sysclk) begin
        if (por != 255) por <= por + 1;
        por_reset_r <= (por != 255);
        io_meta     <= {btn_reset, arm_switch, driver_fault_n};
        io_sync     <= io_meta;
        reset_r     <= (por != 255) || io_sync[2];
        reset_hil_r <= (por != 255) || io_sync[2];
    end
    wire por_reset = por_reset_r;
    wire reset     = reset_r;

    // JTAG USER1 control & telemetry bridge
    reg [31:0] ctrl_reg = 32'd0;
    reg [31:0] cmd_reg  = 32'd0;
    wire       bus_wr_en, bus_rd_en;
    wire [6:0] bus_addr;
    wire [31:0] bus_wdata;
    reg  [31:0] bus_rdata = 32'd0;

    wire       hil_en           = ctrl_reg[0];
    wire       hil_arm          = ctrl_reg[1];
    wire       hil_fault_n      = ~ctrl_reg[2];
    wire       uart_loop_en     = ctrl_reg[3];
    wire       auto_heartbeat   = ctrl_reg[4];
    wire       hil_stall_inj    = ctrl_reg[5];
    wire       hil_bad_enc_inj  = ctrl_reg[6];
    wire [8:0] hil_load_rpm     = ctrl_reg[15:7];

    wire       hil_enc_a, hil_enc_b;
    wire signed [15:0] hil_rpm_x10;
    reg        hil_enc_a_hold = 1'b0, hil_enc_b_hold = 1'b0;
    reg        bad_enc_tog = 1'b0;

    always @(posedge sysclk) begin
        if (reset_hil_r) begin
            hil_enc_a_hold <= 1'b0;
            hil_enc_b_hold <= 1'b0;
            bad_enc_tog    <= 1'b0;
        end else begin
            if (!hil_stall_inj) begin
                hil_enc_a_hold <= hil_enc_a;
                hil_enc_b_hold <= hil_enc_b;
            end
            if (hil_bad_enc_inj)
                bad_enc_tog <= ~bad_enc_tog;
        end
    end

    wire eff_arm     = hil_en ? hil_arm     : io_sync[1];
    wire eff_fault_n = hil_en ? hil_fault_n : io_sync[0];
    wire eff_enc_a   = hil_en ? (hil_bad_enc_inj ? bad_enc_tog : hil_enc_a_hold) : encoder_a;
    wire eff_enc_b   = hil_en ? (hil_bad_enc_inj ? bad_enc_tog : hil_enc_b_hold) : encoder_b;
    wire jtag_uart_tx_wire;
    wire eff_uart_rx = (hil_en || uart_loop_en) ? jtag_uart_tx_wire : uart_rx_pin;

    wire cmd_valid, cmd_enable, cmd_clear, active, link_alive, requested_enable, tick;
    wire [15:0] cmd_target, target;
    wire signed [15:0] rpm;
    wire [9:0] duty;
    wire [7:0] faults, invalid_count;
    wire [7:0] status = {4'b0,requested_enable,link_alive,eff_arm,active};

    motor_core #(.CLK_HZ(CLK_HZ),.PWM_HZ(PWM_HZ),.CPR_MILLI(CPR_MILLI),
                 .ENCODER_INVERT(ENCODER_INVERT)) core (
        .clk(sysclk),.reset(reset),.arm(eff_arm),.driver_fault_n(eff_fault_n),
        .encoder_a(eff_enc_a),.encoder_b(eff_enc_b),.cmd_valid(cmd_valid),
        .cmd_enable(cmd_enable),.cmd_clear(cmd_clear),.cmd_target(cmd_target),
        .pwm_out(motor_in1),.active(active),.link_alive(link_alive),.control_tick(tick),
        .duty_permille(duty),.measured_rpm_x10(rpm),.target_rpm(target),
        .requested_enable(requested_enable),.faults(faults),.invalid_count(invalid_count));
    assign motor_in2 = 0; // One direction, PWM/coast (never reverse or brake).

    hil_motor_plant #(.CLK_HZ(CLK_HZ)) u_hil_plant (
        .clk(sysclk),
        .reset(reset_hil_r),
        .enable(hil_en),
        .pwm_in(motor_in1),
        .load_rpm(hil_load_rpm),
        .enc_a(hil_enc_a),
        .enc_b(hil_enc_b),
        .plant_rpm_x10(hil_rpm_x10)
    );

    serial_link #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) serial (
        .clk(sysclk),.reset(reset_hil_r),.rx(eff_uart_rx),.tx(uart_tx_pin),
        .cmd_valid(cmd_valid),.cmd_enable(cmd_enable),.cmd_clear(cmd_clear),.cmd_target(cmd_target),
        .rpm_x10(rpm),.target_rpm(target),.duty(duty),.status(status),
        .faults(faults),.invalid_count(invalid_count));

    assign led = {requested_enable,link_alive,|faults,active};

    // CRC-8 helper shared by JTAG UART command injector & telemetry verifier
    function [7:0] crc_byte;
        input [7:0] crc, value;
        reg [7:0] c;
        integer i;
        begin
            c = crc ^ value;
            for (i=0;i<8;i=i+1) c = c[7] ? (c << 1) ^ 8'h07 : c << 1;
            crc_byte = c;
        end
    endfunction

    // JTAG-driven 6-byte CRC-8 UART command transmitter (exercises real uart_rx + serial_link)
    localparam integer HB_DIV = (CLK_HZ >= 1000) ? (CLK_HZ / 10) : 100;
    reg [31:0] hb_count = 0;
    reg        send_req = 0;
    reg [7:0]  inj_pkt [0:5];
    reg [2:0]  inj_idx = 0;
    reg [1:0]  inj_state = 0;
    reg        inj_sending = 0, inj_tx_start = 0;
    reg [7:0]  inj_tx_data = 0;
    reg [7:0]  inj_seq = 0;
    wire       inj_tx_busy;

    uart_tx #(.CLKS_PER_BIT(CLK_HZ/BAUD)) u_jtag_cmd_tx (
        .clk(sysclk), .reset(reset_hil_r), .start(inj_tx_start), .data(inj_tx_data),
        .tx(jtag_uart_tx_wire), .busy(inj_tx_busy)
    );

    wire [7:0] cmd_flags_byte = {6'd0, cmd_reg[17], cmd_reg[16]};
    reg  [7:0] inj_crc_acc = 8'd0;
    reg  [1:0] inj_crc_step = 2'd0;

    always @(posedge sysclk) begin
        inj_tx_start <= 1'b0;
        if (reset_hil_r) begin
            hb_count     <= 0;
            inj_sending  <= 0;
            inj_idx      <= 0;
            inj_state    <= 0;
            inj_seq      <= 0;
            inj_crc_acc  <= 0;
            inj_crc_step <= 0;
        end else begin
            if (auto_heartbeat) begin
                if (hb_count >= HB_DIV - 1) hb_count <= 0;
                else hb_count <= hb_count + 1;
            end else begin
                hb_count <= 0;
            end

            if (!inj_sending && (send_req || (auto_heartbeat && hb_count == HB_DIV - 1))) begin
                inj_pkt[0]   <= 8'hA5;
                inj_pkt[1]   <= inj_seq;
                inj_pkt[2]   <= cmd_reg[7:0];
                inj_pkt[3]   <= cmd_reg[15:8];
                inj_pkt[4]   <= cmd_flags_byte;
                inj_crc_acc  <= crc_byte(crc_byte(8'd0, 8'hA5), inj_seq);
                inj_crc_step <= 2'd1;
                inj_seq      <= inj_seq + 8'd1;
                inj_sending  <= 1'b1;
                inj_idx      <= 0;
                inj_state    <= 0;
            end else if (inj_sending) begin
                if (inj_crc_step == 2'd1) begin
                    inj_crc_acc  <= crc_byte(crc_byte(inj_crc_acc, inj_pkt[2]), inj_pkt[3]);
                    inj_crc_step <= 2'd2;
                end else if (inj_crc_step == 2'd2) begin
                    inj_pkt[5]   <= crc_byte(inj_crc_acc, inj_pkt[4]);
                    inj_crc_step <= 2'd0;
                end else begin
                    case (inj_state)
                        0: if (!inj_tx_busy) begin inj_tx_data <= inj_pkt[inj_idx]; inj_tx_start <= 1'b1; inj_state <= 1; end
                        1: if (inj_tx_busy) inj_state <= 2;
                        2: if (!inj_tx_busy) begin
                            if (inj_idx == 3'd5) inj_sending <= 1'b0;
                            else begin inj_idx <= inj_idx + 3'd1; inj_state <= 0; end
                        end
                    endcase
                end
            end
        end
    end

    // Hardware UART telemetry RX monitor (verifies real serial_link.tx frames + CRC-8)
    wire [7:0] mon_byte;
    wire       mon_valid;
    reg [3:0]  mon_idx = 0;
    reg [7:0]  mon_crc = 0;
    reg [7:0]  mon_buf [0:11];
    reg [15:0] rx_good_pkt_cnt = 0;
    reg [15:0] rx_bad_crc_cnt  = 0;
    reg [31:0] last_pkt_w0 = 0, last_pkt_w1 = 0, last_pkt_w2 = 0;
    reg [31:0] snap_pkt_w1 = 0, snap_pkt_w2 = 0;

    uart_rx #(.CLKS_PER_BIT(CLK_HZ/BAUD)) u_mon_uart_rx (
        .clk(sysclk), .reset(reset_hil_r), .rx(uart_tx_pin), .data(mon_byte), .valid(mon_valid)
    );

    always @(posedge sysclk) begin
        if (reset_hil_r) begin
            mon_idx         <= 0;
            mon_crc         <= 0;
            rx_good_pkt_cnt <= 0;
            rx_bad_crc_cnt  <= 0;
            last_pkt_w0     <= 0;
            last_pkt_w1     <= 0;
            last_pkt_w2     <= 0;
        end else if (mon_valid) begin
            if (mon_idx == 0) begin
                if (mon_byte == 8'h5A) begin
                    mon_buf[0] <= mon_byte;
                    mon_crc    <= crc_byte(8'd0, mon_byte);
                    mon_idx    <= 1;
                end
            end else if (mon_idx < 11) begin
                mon_buf[mon_idx] <= mon_byte;
                mon_crc          <= crc_byte(mon_crc, mon_byte);
                mon_idx          <= mon_idx + 4'd1;
            end else begin
                mon_idx <= 0;
                if (mon_byte == mon_crc) begin
                    if (rx_good_pkt_cnt != 16'hFFFF) rx_good_pkt_cnt <= rx_good_pkt_cnt + 16'd1;
                    last_pkt_w0 <= {mon_buf[3], mon_buf[2], mon_buf[1], mon_buf[0]};
                    last_pkt_w1 <= {mon_buf[7], mon_buf[6], mon_buf[5], mon_buf[4]};
                    last_pkt_w2 <= {mon_byte,   mon_buf[10], mon_buf[9], mon_buf[8]};
                end else begin
                    if (rx_bad_crc_cnt != 16'hFFFF) rx_bad_crc_cnt <= rx_bad_crc_cnt + 16'd1;
                end
            end
        end
    end

    // Hardware PWM output monitor (measures actual high cycles per PWM period)
    localparam integer PWM_PER = CLK_HZ / PWM_HZ;
    reg        motor_in1_mon  = 1'b0;
    reg [15:0] pwm_mon_phase  = 0;
    reg [15:0] pwm_mon_acc    = 0;
    reg [15:0] pwm_mon_latch  = 0;
    reg [15:0] pwm_mon_frames = 0;
    always @(posedge sysclk) begin
        if (reset_hil_r) begin
            motor_in1_mon  <= 1'b0;
            pwm_mon_phase  <= 0;
            pwm_mon_acc    <= 0;
            pwm_mon_latch  <= 0;
            pwm_mon_frames <= 0;
        end else begin
            motor_in1_mon <= motor_in1;
            if (pwm_mon_phase >= PWM_PER - 1) begin
                pwm_mon_phase  <= 0;
                pwm_mon_latch  <= pwm_mon_acc + {15'd0, motor_in1_mon};
                pwm_mon_acc    <= 0;
                pwm_mon_frames <= pwm_mon_frames + 16'd1;
            end else begin
                pwm_mon_phase <= pwm_mon_phase + 16'd1;
                pwm_mon_acc   <= pwm_mon_acc + {15'd0, motor_in1_mon};
            end
        end
    end

    wire [31:0] board_status_word = {8'd0, faults, status, 4'd0, led};

    always @(posedge sysclk) begin
        send_req <= 1'b0;
        if (por_reset) begin
            ctrl_reg    <= 32'd0;
            cmd_reg     <= 32'd0;
            snap_pkt_w1 <= 32'd0;
            snap_pkt_w2 <= 32'd0;
            bus_rdata   <= 32'd0;
        end else begin
            if (bus_wr_en) begin
                case (bus_addr)
                    7'h08: ctrl_reg <= bus_wdata;
                    7'h09: begin
                        cmd_reg  <= {6'd0, bus_wdata[25:0]};
                        send_req <= bus_wdata[26];
                    end
                    default: ;
                endcase
            end
            if (bus_rd_en || bus_wr_en) begin
                case (bus_addr)
                    7'h08:   bus_rdata <= bus_wr_en ? bus_wdata : ctrl_reg;
                    7'h09:   bus_rdata <= bus_wr_en ? {6'd0, bus_wdata[25:0]} : cmd_reg;
                    7'h0A:   bus_rdata <= {target, rpm};
                    7'h0B:   bus_rdata <= {faults, status, 6'd0, duty};
                    7'h0C:   bus_rdata <= {invalid_count, 8'd0, hil_rpm_x10};
                    7'h0D:   bus_rdata <= {rx_bad_crc_cnt, rx_good_pkt_cnt};
                    7'h0E: begin
                        bus_rdata <= last_pkt_w0;
                        if (bus_rd_en) begin
                            snap_pkt_w1 <= last_pkt_w1;
                            snap_pkt_w2 <= last_pkt_w2;
                        end
                    end
                    7'h0F:   bus_rdata <= snap_pkt_w1;
                    7'h10:   bus_rdata <= snap_pkt_w2;
                    7'h11:   bus_rdata <= {pwm_mon_frames, pwm_mon_latch};
                    default: bus_rdata <= 32'd0;
                endcase
            end
        end
    end

    jtag_reg_bridge #(
        .FW_ID(32'h5A4D5452),      // "ZMTR"
        .FW_VERSION(32'h00010000)
    ) u_jtag (
        .clk(sysclk),
        .rst(por_reset),
        .board_status(board_status_word),
        .bus_wr_en(bus_wr_en),
        .bus_rd_en(bus_rd_en),
        .bus_addr(bus_addr),
        .bus_wdata(bus_wdata),
        .bus_rdata(bus_rdata)
    );
endmodule
