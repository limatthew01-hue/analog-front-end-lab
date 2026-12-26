`timescale 1ns/1ps
`default_nettype none

// Reusable pure-PL JTAG USER1 (BSCANE2 chain 1) 64-bit register bridge.
// Works identically on AMD Vivado and openXC7 (Yosys + nextpnr-xilinx) over
// the Zybo Z7-20 onboard FT2232H JTAG interface without external UART adapters.
//
// CRC-8/SMBUS (poly 0x07) is pipelined at <= 2 bytes per sysclk cycle so the
// bridge easily clears 125 MHz STA on Artix-7/Zynq-7020 -1 fabric.
//
// Host -> FPGA 64-bit DR frame (LSB shifted first):
//   [31:0]  wdata
//   [39:32] magic (must be 8'hA5)
//   [47:40] crc8  (CRC-8/SMBUS poly 0x07 over bytes: [63:56],[55:48],[31:24],[23:16],[15:8],[7:0])
//   [55:48] seq
//   [62:56] addr
//   [63]    write_en
//
// FPGA -> Host 64-bit DR response frame:
//   [31:0]  rdata
//   [39:32] status ({5'b0, last_crc_err, last_magic_err, 1'b1})
//   [47:40] crc8   (CRC-8/SMBUS poly 0x07 over bytes: 8'h5A, last_seq, status, rdata[31:24..7:0])
//   [55:48] last_seq
//   [63:56] 8'h5A
module jtag_reg_bridge #(
    parameter [31:0] FW_ID      = 32'h5A594230,
    parameter [31:0] FW_VERSION = 32'h00010000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [31:0] board_status,
    output reg         bus_wr_en = 1'b0,
    output reg         bus_rd_en = 1'b0,
    output reg  [6:0]  bus_addr  = 7'd0,
    output reg  [31:0] bus_wdata = 32'd0,
    input  wire [31:0] bus_rdata
);
    wire bscan_capture;
    wire bscan_drck;
    wire bscan_reset;
    wire bscan_runtest;
    wire bscan_sel;
    wire bscan_shift;
    wire bscan_tck;
    wire bscan_tdi;
    wire bscan_tms;
    wire bscan_update;
    wire bscan_tdo;

    BSCANE2 #(
        .DISABLE_JTAG("FALSE"),
        .JTAG_CHAIN(1)
    ) u_bscan (
        .CAPTURE(bscan_capture),
        .DRCK(bscan_drck),
        .RESET(bscan_reset),
        .RUNTEST(bscan_runtest),
        .SEL(bscan_sel),
        .SHIFT(bscan_shift),
        .TCK(bscan_tck),
        .TDI(bscan_tdi),
        .TDO(bscan_tdo),
        .TMS(bscan_tms),
        .UPDATE(bscan_update)
    );

    function [7:0] crc8_step;
        input [7:0] crc;
        input [7:0] data_byte;
        reg [7:0] c;
        integer i;
        begin
            c = crc ^ data_byte;
            for (i = 0; i < 8; i = i + 1)
                c = c[7] ? ((c << 1) ^ 8'h07) : (c << 1);
            crc8_step = c;
        end
    endfunction

    function [7:0] crc8_2bytes;
        input [7:0] crc;
        input [7:0] b_hi;
        input [7:0] b_lo;
        begin
            crc8_2bytes = crc8_step(crc8_step(crc, b_hi), b_lo);
        end
    endfunction

    function [7:0] calc_resp_crc;
        input [7:0] seq_in, st_in;
        input [31:0] rdata_in;
        reg [7:0] c;
        begin
            c = crc8_step(8'h00, 8'h5A);
            c = crc8_step(c, seq_in);
            c = crc8_step(c, st_in);
            c = crc8_step(c, rdata_in[31:24]);
            c = crc8_step(c, rdata_in[23:16]);
            c = crc8_step(c, rdata_in[15:8]);
            c = crc8_step(c, rdata_in[7:0]);
            calc_resp_crc = c;
        end
    endfunction

    // TCK domain shift register; resp_hold is multi-cycle static across CAPTURE/SHIFT.
    reg [63:0] resp_hold = 64'h0;
    reg [63:0] dr_shift  = 64'h0;
    assign bscan_tdo = dr_shift[0];

    always @(posedge bscan_tck) begin
        if (bscan_reset) begin
            dr_shift <= 64'h0;
        end else if (bscan_sel) begin
            if (bscan_capture)
                dr_shift <= resp_hold;
            else if (bscan_shift)
                dr_shift <= {bscan_tdi, dr_shift[63:1]};
        end
    end

    // Synchronize SEL && UPDATE into sysclk domain. dr_shift stops changing at EXIT1-DR.
    (* ASYNC_REG = "TRUE" *) reg [2:0] upd_sync = 3'b000;
    always @(posedge clk) begin
        if (rst)
            upd_sync <= 3'b000;
        else
            upd_sync <= {upd_sync[1:0], (bscan_sel && bscan_update)};
    end
    wire upd_pulse = (upd_sync[2:1] == 2'b01);

    reg [31:0] sysclk_cycles  = 32'd0;
    reg [31:0] scratch_reg    = 32'hCAFEBABE;
    reg [15:0] cmd_ok_count   = 16'd0;
    reg [15:0] crc_err_count  = 16'd0;
    reg        last_crc_err   = 1'b0;
    reg        last_magic_err = 1'b0;
    reg [7:0]  last_seq       = 8'd0;

    reg [63:0] cmd_latch     = 64'd0;
    reg [7:0]  req_crc_acc   = 8'd0;
    reg [7:0]  resp_crc_acc  = 8'd0;
    reg        use_bus_rdata = 1'b0;
    reg [3:0]  state         = 4'd0;

    localparam [3:0] ST_IDLE        = 4'd0,
                     ST_REQ_CRC1    = 4'd1,
                     ST_REQ_CRC2    = 4'd2,
                     ST_REQ_CRC3    = 4'd3,
                     ST_EXEC        = 4'd4,
                     ST_WAIT_BUS    = 4'd5,
                     ST_LATCH_RDATA = 4'd6,
                     ST_RESP1       = 4'd7,
                     ST_FINISH      = 4'd8;

    wire        cmd_we    = cmd_latch[63];
    wire [6:0]  cmd_addr  = cmd_latch[62:56];
    wire [7:0]  cmd_seq   = cmd_latch[55:48];
    wire [7:0]  cmd_crc   = cmd_latch[47:40];
    wire [7:0]  cmd_magic = cmd_latch[39:32];
    wire [31:0] cmd_wdata = cmd_latch[31:0];

    wire magic_ok = (cmd_magic == 8'hA5);
    wire crc_ok   = (cmd_crc == req_crc_acc);

    reg [31:0] resp_rdata = 32'd0;
    wire [7:0] resp_status = {5'b0, last_crc_err, last_magic_err, 1'b1};
    wire [7:0] init_crc = calc_resp_crc(8'h00, 8'h01, FW_ID);

    always @(posedge clk) begin
        bus_wr_en <= 1'b0;
        bus_rd_en <= 1'b0;

        if (rst) begin
            sysclk_cycles  <= 32'd0;
            scratch_reg    <= 32'hCAFEBABE;
            cmd_ok_count   <= 16'd0;
            crc_err_count  <= 16'd0;
            last_crc_err   <= 1'b0;
            last_magic_err <= 1'b0;
            last_seq       <= 8'd0;
            req_crc_acc    <= 8'd0;
            resp_crc_acc   <= 8'd0;
            use_bus_rdata  <= 1'b0;
            state          <= ST_IDLE;
            resp_rdata     <= FW_ID;
            resp_hold      <= {8'h5A, 8'h00, init_crc, 8'h01, FW_ID};
        end else begin
            sysclk_cycles <= sysclk_cycles + 32'd1;

            case (state)
                ST_IDLE: begin
                    if (upd_pulse) begin
                        cmd_latch   <= dr_shift;
                        req_crc_acc <= 8'h00;
                        state       <= ST_REQ_CRC1;
                    end
                end

                ST_REQ_CRC1: begin
                    req_crc_acc <= crc8_2bytes(8'h00, cmd_latch[63:56], cmd_latch[55:48]);
                    state       <= ST_REQ_CRC2;
                end

                ST_REQ_CRC2: begin
                    req_crc_acc <= crc8_2bytes(req_crc_acc, cmd_latch[31:24], cmd_latch[23:16]);
                    state       <= ST_REQ_CRC3;
                end

                ST_REQ_CRC3: begin
                    req_crc_acc <= crc8_2bytes(req_crc_acc, cmd_latch[15:8], cmd_latch[7:0]);
                    state       <= ST_EXEC;
                end

                ST_EXEC: begin
                    last_seq <= cmd_seq;
                    if (!magic_ok || !crc_ok) begin
                        last_magic_err <= !magic_ok;
                        last_crc_err   <= magic_ok && !crc_ok;
                        use_bus_rdata  <= 1'b0;
                        if (crc_err_count != 16'hFFFF)
                            crc_err_count <= crc_err_count + 16'd1;
                        resp_rdata <= {crc_err_count, cmd_ok_count};
                        state      <= ST_WAIT_BUS;
                    end else begin
                        last_magic_err <= 1'b0;
                        last_crc_err   <= 1'b0;
                        use_bus_rdata  <= (cmd_addr >= 7'h08);
                        if (cmd_ok_count != 16'hFFFF)
                            cmd_ok_count <= cmd_ok_count + 16'd1;

                        if (cmd_addr >= 7'h08) begin
                            bus_addr  <= cmd_addr;
                            bus_wdata <= cmd_wdata;
                            bus_wr_en <= cmd_we;
                            bus_rd_en <= !cmd_we;
                        end else begin
                            case (cmd_addr)
                                7'h00: resp_rdata <= FW_ID;
                                7'h01: resp_rdata <= FW_VERSION;
                                7'h02: resp_rdata <= sysclk_cycles;
                                7'h03: begin
                                    if (cmd_we) scratch_reg <= cmd_wdata;
                                    resp_rdata <= cmd_we ? cmd_wdata : scratch_reg;
                                end
                                7'h04: resp_rdata <= board_status;
                                7'h05: resp_rdata <= {crc_err_count, cmd_ok_count};
                                default: resp_rdata <= 32'h00000000;
                            endcase
                        end
                        state <= ST_WAIT_BUS;
                    end
                end

                ST_WAIT_BUS: begin
                    // External bus_wr_en / bus_rd_en is sampled on this edge;
                    // compute first 3 response CRC bytes (8'h5A constant + last_seq + resp_status).
                    resp_crc_acc <= crc8_2bytes(crc8_step(8'h00, 8'h5A), last_seq, resp_status);
                    state        <= ST_LATCH_RDATA;
                end

                ST_LATCH_RDATA: begin
                    if (use_bus_rdata)
                        resp_rdata <= bus_rdata;
                    state <= ST_RESP1;
                end

                ST_RESP1: begin
                    resp_crc_acc <= crc8_2bytes(resp_crc_acc, resp_rdata[31:24], resp_rdata[23:16]);
                    state        <= ST_FINISH;
                end

                ST_FINISH: begin
                    resp_hold <= {
                        8'h5A,
                        last_seq,
                        crc8_2bytes(resp_crc_acc, resp_rdata[15:8], resp_rdata[7:0]),
                        resp_status,
                        resp_rdata
                    };
                    state <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
