`timescale 1ns/1ps
`default_nettype none

// Reusable pure-PL JTAG USER1 (BSCANE2 chain 1) 64-bit register bridge.
// Works identically on AMD Vivado and openXC7 (Yosys + nextpnr-xilinx) over
// the Zybo Z7-20 onboard FT2232H JTAG interface without external UART adapters.
//
// Uses closed-form GF(2) CRC-8/SMBUS over a single byte-shift register (`crc_sr`)
// so the critical path inside the bridge is <= 2 LUT levels (>300 MHz capable).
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

    // Closed-form GF(2) CRC-8/SMBUS (poly 0x07) matrix multiplication: <= 2 LUT levels.
    function [7:0] crc8_step;
        input [7:0] crc;
        input [7:0] data_byte;
        reg [7:0] t;
        begin
            t = crc ^ data_byte;
            crc8_step[0] = t[0] ^ t[6] ^ t[7];
            crc8_step[1] = t[0] ^ t[1] ^ t[6];
            crc8_step[2] = t[0] ^ t[1] ^ t[2] ^ t[6];
            crc8_step[3] = t[1] ^ t[2] ^ t[3] ^ t[7];
            crc8_step[4] = t[2] ^ t[3] ^ t[4];
            crc8_step[5] = t[3] ^ t[4] ^ t[5];
            crc8_step[6] = t[4] ^ t[5] ^ t[6];
            crc8_step[7] = t[5] ^ t[6] ^ t[7];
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
    reg [55:0] crc_sr        = 56'd0;
    reg [7:0]  crc_acc       = 8'd0;
    reg [2:0]  crc_rem       = 3'd0;
    reg        magic_ok_r    = 1'b0;
    reg        crc_ok_r      = 1'b0;
    reg        is_ext_addr_r = 1'b0;
    reg        use_bus_rdata = 1'b0;
    reg [2:0]  state         = 3'd0;

    localparam [2:0] ST_IDLE        = 3'd0,
                     ST_REQ_CRC     = 3'd1,
                     ST_CHK         = 3'd2,
                     ST_EXEC        = 3'd3,
                     ST_WAIT_BUS    = 3'd4,
                     ST_LATCH_RDATA = 3'd5,
                     ST_RESP_CRC    = 3'd6,
                     ST_FINISH      = 3'd7;

    wire        cmd_we    = cmd_latch[63];
    wire [6:0]  cmd_addr  = cmd_latch[62:56];
    wire [7:0]  cmd_seq   = cmd_latch[55:48];
    wire [7:0]  cmd_crc   = cmd_latch[47:40];
    wire [7:0]  cmd_magic = cmd_latch[39:32];
    wire [31:0] cmd_wdata = cmd_latch[31:0];

    reg [31:0] resp_rdata = 32'd0;
    wire [7:0] resp_status = {5'b0, last_crc_err, last_magic_err, 1'b1};
    wire [31:0] selected_rdata = use_bus_rdata ? bus_rdata : resp_rdata;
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
            crc_sr         <= 56'd0;
            crc_acc        <= 8'd0;
            crc_rem        <= 3'd0;
            magic_ok_r     <= 1'b0;
            crc_ok_r       <= 1'b0;
            is_ext_addr_r  <= 1'b0;
            use_bus_rdata  <= 1'b0;
            state          <= ST_IDLE;
            resp_rdata     <= FW_ID;
            resp_hold      <= {8'h5A, 8'h00, init_crc, 8'h01, FW_ID};
        end else begin
            sysclk_cycles <= sysclk_cycles + 32'd1;

            case (state)
                ST_IDLE: begin
                    if (upd_pulse) begin
                        cmd_latch <= dr_shift;
                        crc_sr    <= {dr_shift[63:48], dr_shift[31:0], 8'h00};
                        crc_acc   <= 8'd0;
                        crc_rem   <= 3'd5;
                        state     <= ST_REQ_CRC;
                    end
                end

                ST_REQ_CRC: begin
                    crc_acc <= crc8_step(crc_acc, crc_sr[55:48]);
                    crc_sr  <= {crc_sr[47:0], 8'h00};
                    if (crc_rem == 3'd0)
                        state <= ST_CHK;
                    else
                        crc_rem <= crc_rem - 3'd1;
                end

                ST_CHK: begin
                    magic_ok_r    <= (cmd_magic == 8'hA5);
                    crc_ok_r      <= (cmd_crc == crc_acc);
                    is_ext_addr_r <= (cmd_addr >= 7'h08);
                    state         <= ST_EXEC;
                end

                ST_EXEC: begin
                    last_seq <= cmd_seq;
                    if (!magic_ok_r || !crc_ok_r) begin
                        last_magic_err <= !magic_ok_r;
                        last_crc_err   <= magic_ok_r && !crc_ok_r;
                        use_bus_rdata  <= 1'b0;
                        if (crc_err_count != 16'hFFFF)
                            crc_err_count <= crc_err_count + 16'd1;
                        resp_rdata <= {crc_err_count, cmd_ok_count};
                        state      <= ST_WAIT_BUS;
                    end else begin
                        last_magic_err <= 1'b0;
                        last_crc_err   <= 1'b0;
                        use_bus_rdata  <= is_ext_addr_r;
                        if (cmd_ok_count != 16'hFFFF)
                            cmd_ok_count <= cmd_ok_count + 16'd1;

                        if (is_ext_addr_r) begin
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
                    // External bus_wr_en / bus_rd_en is sampled on this edge.
                    state <= ST_LATCH_RDATA;
                end

                ST_LATCH_RDATA: begin
                    resp_rdata <= selected_rdata;
                    crc_sr     <= {8'h5A, last_seq, resp_status, selected_rdata};
                    crc_acc    <= 8'd0;
                    crc_rem    <= 3'd6;
                    state      <= ST_RESP_CRC;
                end

                ST_RESP_CRC: begin
                    crc_acc <= crc8_step(crc_acc, crc_sr[55:48]);
                    crc_sr  <= {crc_sr[47:0], 8'h00};
                    if (crc_rem == 3'd0)
                        state <= ST_FINISH;
                    else
                        crc_rem <= crc_rem - 3'd1;
                end

                ST_FINISH: begin
                    resp_hold <= {8'h5A, last_seq, crc_acc, resp_status, resp_rdata};
                    state     <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
