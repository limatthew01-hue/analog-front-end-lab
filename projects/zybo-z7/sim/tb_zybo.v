`timescale 1ns/1ps
`default_nettype none
module tb_zybo;
    reg clk = 0;
    always #4 clk = ~clk; // 125 MHz / 8 ns period.
    reg rst = 1;
    reg enable = 0;
    reg [3:0] sw = 0, level = 0;
    wire [3:0] mirror, count, fast_count;
    wire pwm;
    reg [2:0] btn = 0;
    reg [3:0] board_sw = 0;
    wire [3:0] board_led;
    integer n, j, cycle, high_cycles, expected, csv;
    reg [3:0] held;

    switch_led u_mirror (.sw(sw), .led(mirror));
    counter_ce #(.TICK_CYCLES(4)) u_count (
        .clk(clk), .rst(rst), .enable(enable), .count(count)
    );
    counter_ce #(.TICK_CYCLES(1)) u_fast (
        .clk(clk), .rst(rst), .enable(enable), .count(fast_count)
    );
    pwm_led u_pwm (.clk(clk), .rst(rst), .level(level), .pwm(pwm));
    zybo_demo #(.TICK_CYCLES(4)) u_board (
        .sysclk(clk), .sw(board_sw), .btn(btn), .led(board_led)
    );

    task tick;
        begin @(posedge clk); #1; end
    endtask
    task step;
        begin @(negedge clk); tick; end
    endtask

    initial begin
        $dumpfile("build/zybo.vcd");
        $dumpvars(0, tb_zybo);
        csv = $fopen("build/pwm_samples.csv", "w");
        if (csv == 0) $fatal(1, "Cannot write PWM samples");
        $fdisplay(csv, "level,cycle,pwm");

        for (n = 0; n < 16; n = n + 1) begin
            sw = n; #1;
            if (mirror !== sw) $fatal(1, "Switch mapping failed at %0d", n);
        end
        $display("PASS switch mapping: all 16 inputs");

        @(negedge clk); rst = 1; enable = 0; tick;
        if (count !== 0 || fast_count !== 0 || pwm !== 0)
            $fatal(1, "Reset failed");
        @(negedge clk); rst = 0; enable = 1;
        for (n = 1; n <= 64; n = n + 1) begin
            tick;
            if (count !== ((n / 4) % 16))
                $fatal(1, "Counter cadence/wrap failed at cycle %0d", n);
            if (fast_count !== (n % 16))
                $fatal(1, "One-cycle divider failed at cycle %0d", n);
            @(negedge clk);
        end
        enable = 0; held = count;
        repeat (7) begin
            tick;
            if (count !== held) $fatal(1, "Disabled counter changed");
            @(negedge clk);
        end
        enable = 1;
        for (n = 1; n <= 4; n = n + 1) begin
            tick;
            if (count !== ((n == 4) ? 4'd1 : held))
                $fatal(1, "Resume interval failed");
            @(negedge clk);
        end
        rst = 1; tick;
        if (count !== 0) $fatal(1, "Counter reset while active failed");
        $display("PASS counter: reset, cadence, wrap, hold, resume, divisor=1");

        for (n = 0; n < 16; n = n + 1) begin
            @(negedge clk); rst = 1; level = n; tick;
            @(negedge clk); rst = 0;
            // The first wrap captures level; this is the next frame's phase 0.
            for (j = 0; j < 256; j = j + 1) begin
                tick;
                if (j < 255) @(negedge clk);
            end
            high_cycles = 0;
            for (cycle = 0; cycle < 256; cycle = cycle + 1) begin
                if (pwm === 1'b1) high_cycles = high_cycles + 1;
                else if (pwm !== 1'b0) $fatal(1, "Unknown PWM value");
                $fdisplay(csv, "%0d,%0d,%0d", n, cycle, pwm);
                if (cycle < 255) step;
            end
            expected = (n == 15) ? 256 : n * 16;
            if (high_cycles != expected)
                $fatal(1, "PWM level %0d: expected %0d high, got %0d", n, expected, high_cycles);
        end
        $display("PASS PWM: all 16 levels, including 0%% and 100%%");

        // A change partway through a frame must wait for the next boundary.
        @(negedge clk); rst = 1; level = 4; tick;
        @(negedge clk); rst = 0;
        tick;
        repeat (255) step; // phase 0, active level 4
        repeat (96) step;  // phase 96: a 25% pulse is already low
        @(negedge clk); level = 12; tick; // phase 97, still old duty
        if (pwm !== 0) $fatal(1, "Duty changed in the middle of a frame");
        repeat (158) begin
            step;
            if (pwm !== 0) $fatal(1, "Extra pulse before frame boundary");
        end
        step; // phase 0: new 75% pulse begins
        if (pwm !== 1) $fatal(1, "New duty missing at frame boundary");
        high_cycles = 0;
        for (cycle = 0; cycle < 256; cycle = cycle + 1) begin
            if (pwm) high_cycles = high_cycles + 1;
            if (cycle < 255) step;
        end
        if (high_cycles != 192) $fatal(1, "New 75%% frame has incorrect width");
        @(negedge clk); rst = 1; tick;
        if (pwm !== 0) $fatal(1, "PWM did not clear on reset");
        $display("PASS PWM: frame-boundary update and reset");

        // Top-level checks include startup, input synchronization, mode priority.
        @(negedge clk); btn = 0; board_sw = 4'b1010;
        repeat (6) step;
        if (board_led !== 4'b1010) $fatal(1, "Top-level switch mode failed");
        @(negedge clk); btn = 3'b001;
        repeat (3) step;
        if (board_led !== 0) $fatal(1, "Top-level reset failed");
        @(negedge clk); btn = 3'b010;
        repeat (3) step;
        if (board_led !== 0) $fatal(1, "Counter mode initial value failed");
        repeat (4) step;
        if (board_led !== 1) $fatal(1, "Top-level counter mode failed");
        @(negedge clk); btn = 3'b100; board_sw = 15;
        repeat (520) step;
        if (board_led !== 4'b1111) $fatal(1, "Top-level PWM full scale failed");
        @(negedge clk); btn = 3'b110;
        repeat (3) step;
        if (board_led !== 0) $fatal(1, "Reserved mode failed");
        $display("PASS top level: synchronized switch, reset, counter, PWM, reserved mode");
        $fclose(csv);
        $display("ALL CHECKS PASSED");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "Simulation timeout");
    end
endmodule
`default_nettype wire
