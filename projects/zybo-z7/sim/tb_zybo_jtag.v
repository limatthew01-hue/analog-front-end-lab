`timescale 1ns/1ps
`default_nettype none

module tb_zybo_jtag;
    reg clk = 0;
    always #4 clk = ~clk; // 125 MHz
    reg [3:0] sw  = 4'b0101;
    reg [2:0] btn = 3'b000;
    wire [3:0] led;

    zybo_demo #(.TICK_CYCLES(4)) dut (
        .sysclk(clk), .sw(sw), .btn(btn), .led(led)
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
            #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_capture = 0;
            tb_jtag_drv.bscan_shift   = 1;
            rx_word = 64'd0;
            for (k = 0; k < 64; k = k + 1) begin
                rx_word[k] = tb_jtag_drv.bscan_tdo;
                tb_jtag_drv.bscan_tdi = tx_word[k];
                #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            end
            tb_jtag_drv.bscan_shift = 0;
            #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_update = 1;
            #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_update = 0;
            tb_jtag_drv.bscan_runtest = 1;
            #200;
        end
    endtask

    reg [63:0] rx;
    integer level_idx;
    initial begin
        // Wait for startup reset + automatic BIST completion (~9000 clocks = 72 us)
        repeat (10000) @(posedge clk);

        // 1. Read FW_ID and BIST status
        jtag_scan64(make_req(1'b0, 7'h0B, 8'h01, 32'd0), rx);
        if (rx[31:0] !== 32'h5A594231)
            $fatal(1, "Expected FW_ID 5A594231, got %h", rx[31:0]);

        jtag_scan64(make_req(1'b0, 7'h0C, 8'h02, 32'd0), rx);
        // Expected BIST status: done=1, pass=1, fail=0, checks=16+64+4+16 = 100
        if (rx[2:0] !== 3'b011 || rx[18:3] !== 16'd100)
            $fatal(1, "BIST failed or unexpected count: %h", rx[31:0]);
        $display("PASS BIST: 100/100 checks passed");

        jtag_scan64(make_req(1'b0, 7'h04, 8'h03, 32'd0), rx);
        $display("BIST CRC-32 = 0x%08h", rx[31:0]);

        // 2. Drive virtual switches via JTAG override in switch mirror mode
        jtag_scan64(make_req(1'b1, 7'h08, 8'h04, 32'h0000008A), rx); // override_en=1, sw=4'b1010, btn=0
        repeat (10) @(posedge clk);
        if (led !== 4'b1010)
            $fatal(1, "Virtual override switch mode failed: led=%b", led);

        // 3. Drive PWM mode (btn[2:1]=2'b10 -> btn=3'b100) for levels 0, 4, 8, 12, 15
        for (level_idx = 0; level_idx < 5; level_idx = level_idx + 1) begin : pwm_chk
            reg [3:0] lvl;
            reg [8:0] exp_hi;
            case (level_idx)
                0: begin lvl = 4'd0;  exp_hi = 9'd0;   end
                1: begin lvl = 4'd4;  exp_hi = 9'd64;  end
                2: begin lvl = 4'd8;  exp_hi = 9'd128; end
                3: begin lvl = 4'd12; exp_hi = 9'd192; end
                default: begin lvl = 4'd15; exp_hi = 9'd256; end
            endcase
            jtag_scan64(make_req(1'b1, 7'h08, 8'h10 + level_idx[7:0], {24'd0, 1'b1, 3'b100, lvl}), rx);
            repeat (600) @(posedge clk);
            jtag_scan64(make_req(1'b0, 7'h09, 8'h20 + level_idx[7:0], 32'd0), rx);
            jtag_scan64(make_req(1'b0, 7'h00, 8'h30 + level_idx[7:0], 32'd0), rx);
            if (rx[8:0] !== exp_hi)
                $fatal(1, "PWM level %0d expected %0d high cycles, got %0d", lvl, exp_hi, rx[8:0]);
        end
        $display("PASS JTAG virtual override + hardware PWM capture (0, 64, 128, 192, 256)");
        $finish;
    end
endmodule
`default_nettype wire
