`timescale 1ns/1ps
`default_nettype none

// End-to-end JTAG -> internal CRC-8 UART TX -> serial_link -> motor_core ->
// 20 kHz PWM -> HIL motor plant -> quadrature decoder -> UART telemetry RX test.
module tb_hil_jtag;
    reg clk = 0;
    always #2500 clk = ~clk; // 200 kHz scaled clock (same scaling as tb_closed_loop)

    wire in1, in2, tx;
    wire [3:0] led;

    motor_top #(
        .CLK_HZ(200000),
        .BAUD(10000),
        .PWM_HZ(1000)
    ) dut (
        .sysclk(clk),
        .btn_reset(1'b0),
        .arm_switch(1'b0),
        .encoder_a(1'b0),
        .encoder_b(1'b0),
        .driver_fault_n(1'b1),
        .uart_rx_pin(1'b1),
        .motor_in1(in1),
        .motor_in2(in2),
        .uart_tx_pin(tx),
        .led(led)
    );

    function [7:0] crc8_step;
        input [7:0] crc, val;
        reg [7:0] c;
        integer i;
        begin
            c = crc ^ val;
            for (i = 0; i < 8; i = i + 1)
                c = c[7] ? ((c << 1) ^ 8'h07) : (c << 1);
            crc8_step = c;
        end
    endfunction

    function [63:0] make_req;
        input        we;
        input [6:0]  addr;
        input [7:0]  seq;
        input [31:0] wdata;
        reg [7:0] b0, c;
        begin
            b0 = {we, addr};
            c = crc8_step(8'h00, b0);
            c = crc8_step(c, seq);
            c = crc8_step(c, wdata[31:24]);
            c = crc8_step(c, wdata[23:16]);
            c = crc8_step(c, wdata[15:8]);
            c = crc8_step(c, wdata[7:0]);
            make_req = {b0, seq, c, 8'hA5, wdata};
        end
    endfunction

    task jtag_scan64;
        input  [63:0] tx_word;
        output [63:0] rx_word;
        integer k;
        begin
            tb_jtag_drv.bscan_sel = 1;
            tb_jtag_drv.bscan_runtest = 0;
            tb_jtag_drv.bscan_capture = 1;
            tb_jtag_drv.bscan_shift   = 0;
            tb_jtag_drv.bscan_update  = 0;
            #10000; tb_jtag_drv.bscan_tck = 1; #10000; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_capture = 0;
            tb_jtag_drv.bscan_shift   = 1;
            rx_word = 64'd0;
            for (k = 0; k < 64; k = k + 1) begin
                rx_word[k] = tb_jtag_drv.bscan_tdo;
                tb_jtag_drv.bscan_tdi = tx_word[k];
                #10000; tb_jtag_drv.bscan_tck = 1; #10000; tb_jtag_drv.bscan_tck = 0;
            end
            tb_jtag_drv.bscan_shift = 0;
            #10000; tb_jtag_drv.bscan_tck = 1; #10000; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_update = 1;
            #10000; tb_jtag_drv.bscan_tck = 1; #10000; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_update = 0;
            tb_jtag_drv.bscan_runtest = 1;
            repeat (25) @(posedge clk);
        end
    endtask

    reg [63:0] rx;
    reg signed [15:0] meas_rpm_x10;
    reg [15:0] good_pkts, bad_pkts;
    reg [31:0] snap0, snap1, snap2;
    initial begin
        repeat (300) @(posedge clk);

        // Read FW_ID
        jtag_scan64(make_req(1'b0, 7'h08, 8'h01, 32'd0), rx);
        if (rx[31:0] !== 32'h5A4D5452)
            $fatal(1, "Expected FW_ID 5A4D5452, got %h", rx[31:0]);

        // Enable HIL plant + arm + auto heartbeat: hil_en=1, hil_arm=1, auto_heartbeat=1 -> 0x13
        jtag_scan64(make_req(1'b1, 7'h08, 8'h02, 32'h00000013), rx);
        // Send target=300 RPM, enable=1, send_once=1 -> (1<<26)|(1<<16)|300 = 0x0401012C
        jtag_scan64(make_req(1'b1, 7'h09, 8'h03, 32'h0401012C), rx);

        // Run ~1.4 s of scaled simulation for closed-loop convergence
        repeat (280000) @(posedge clk);

        jtag_scan64(make_req(1'b0, 7'h0A, 8'h04, 32'd0), rx);
        jtag_scan64(make_req(1'b0, 7'h0D, 8'h05, 32'd0), rx);
        meas_rpm_x10 = rx[15:0];
        jtag_scan64(make_req(1'b0, 7'h0B, 8'h06, 32'd0), rx);
        good_pkts = rx[15:0];
        bad_pkts  = rx[31:16];
        jtag_scan64(make_req(1'b0, 7'h00, 8'h07, 32'd0), rx);

        $display("HIL closed-loop: meas_rpm_x10=%0d duty=%0d status=0x%02h faults=%0d uart_good=%0d uart_bad=%0d",
                 meas_rpm_x10, rx[9:0], rx[23:16], rx[31:24], good_pkts, bad_pkts);
        if (meas_rpm_x10 < 2850 || meas_rpm_x10 > 3150)
            $fatal(1, "HIL closed-loop did not track 300 RPM: %0d", meas_rpm_x10);
        if (rx[31:24] !== 8'd0 || rx[23:16] !== 8'h0F)
            $fatal(1, "Unexpected HIL status/faults: status=%02h faults=%0d", rx[23:16], rx[31:24]);
        if (good_pkts < 5 || bad_pkts !== 0)
            $fatal(1, "UART telemetry CRC monitor failed: good=%0d bad=%0d", good_pkts, bad_pkts);

        // Apply 90 RPM load step and verify disturbance rejection
        jtag_scan64(make_req(1'b1, 7'h08, 8'h08, (32'd90 << 7) | 32'h00000013), rx);
        repeat (280000) @(posedge clk);
        jtag_scan64(make_req(1'b0, 7'h0A, 8'h09, 32'd0), rx);
        jtag_scan64(make_req(1'b0, 7'h0B, 8'h0A, 32'd0), rx);
        meas_rpm_x10 = rx[15:0];
        jtag_scan64(make_req(1'b0, 7'h00, 8'h0B, 32'd0), rx);
        $display("HIL post-load: meas_rpm_x10=%0d duty=%0d faults=%0d", meas_rpm_x10, rx[9:0], rx[31:24]);
        if (meas_rpm_x10 < 2900 || meas_rpm_x10 > 3100 || rx[9:0] <= 450 || rx[31:24] !== 8'd0)
            $fatal(1, "HIL load rejection failed: rpm_x10=%0d duty=%0d faults=%0d", meas_rpm_x10, rx[9:0], rx[31:24]);

        jtag_scan64(make_req(1'b0, 7'h0E, 8'h0C, 32'd0), rx);
        jtag_scan64(make_req(1'b0, 7'h0F, 8'h0D, 32'd0), rx); snap0 = rx[31:0];
        jtag_scan64(make_req(1'b0, 7'h10, 8'h0E, 32'd0), rx); snap1 = rx[31:0];
        jtag_scan64(make_req(1'b0, 7'h00, 8'h0F, 32'd0), rx); snap2 = rx[31:0];
        if (snap0[7:0] !== 8'h5A || snap1[15:0] !== 16'd300 || snap2[15:8] !== 8'd0)
            $fatal(1, "Atomic packet snapshot mismatch: %h %h %h", snap0, snap1, snap2);

        $display("PASS tb_hil_jtag: JTAG command -> CRC-8 UART -> PI/PWM -> HIL plant -> quadrature -> UART RX");
        $finish;
    end
endmodule
`default_nettype wire
