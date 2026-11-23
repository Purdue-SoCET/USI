`timescale 1ns/1ps

// Real controller + shared FIFO/shifters. No fabricated datapath handshakes.
// SDA outputs use open-drain convention: one releases, zero pulls low.
module usi_i2c_tb;
    import usi_datapath_pkg::*;
    localparam int FIFO_SIZE = 16;
    logic CLK = 0;
    always #5 CLK = !CLK;
    logic nRST = 0;
    logic en = 0, start = 0, abort = 0, rwconfig = 1;
    logic [15:0] div = 8;
    logic scl, busy;
    // Peripheral stretch indication: high unless the peripheral holds SCL low.
    logic slave_scl = 1;
    logic slave_sda = 1;
    wire sda = dp_status.tx_bit & slave_sda;
    dp_cmd_t i2c_dp_cmd;
    dp_status_t dp_status;
    usi_mode_t active_mode = MODE_IDLE;
    logic [31:0] tx_wdata = 0;
    logic tx_wen = 0, rx_ren = 0;
    logic [31:0] rx_rdata;
    logic [2:0] rx_read_valid_bytes;
    logic [4:0] tx_count, rx_count;
    logic tx_full, tx_empty, rx_full, rx_empty, fifo_error, split_ready;
    int failures = 0, checks = 0;

    I2C controller (
        .clk(CLK), .n_rst(nRST), .rwconfig(rwconfig), .addr_config(1'b1),
        .en(en), .start(start), .abort(abort), .div(div),
        .scl_in(slave_scl), .read_done(1'b1), .dp_in(dp_status),
        .dp_out(i2c_dp_cmd), .scl(scl), .i2c_busy(busy)
    );
    usi_datapath #(.FIFO_SIZE(FIFO_SIZE)) datapath (
        .CLK(CLK), .nRST(nRST), .active_mode(active_mode), .dp_clear(abort),
        .uart_dp_cmd('0), .spi_dp_cmd('0), .i2c_dp_cmd(i2c_dp_cmd),
        .rx_bit_i(sda), .dp_status(dp_status),
        .tx_wdata(tx_wdata), .tx_wen(tx_wen), .rx_ren(rx_ren),
        .tx_flush(1'b0), .rx_flush(1'b0), .error_clear(1'b0),
        .protocol_busy(busy), .split_apply(1'b0), .fifo_tx_start(5'd8),
        .split_ready(split_ready), .rx_rdata(rx_rdata),
        .rx_read_valid_bytes(rx_read_valid_bytes),
        .tx_full(tx_full), .tx_empty(tx_empty), .rx_full(rx_full),
        .rx_empty(rx_empty), .fifo_error(fifo_error),
        .tx_count(tx_count), .rx_count(rx_count)
    );

    task automatic tick;
        @(negedge CLK);
    endtask
    task automatic check(input logic ok, input string description);
        checks++;
        if (ok !== 1'b1) begin
            failures++;
            $display("FAIL div=%0d write=%b: %s (state=%0d SCL=%b SDA=%b TX=%0d RX=%0d)",
                div, rwconfig, description, controller.state, scl, sda, tx_count, rx_count);
        end
    endtask
    task automatic reset_dut;
        nRST = 0;
        en = 0;
        start = 0;
        abort = 0;
        slave_sda = 1;
        slave_scl = 1;
        tx_wen = 0;
        rx_ren = 0;
        active_mode = MODE_IDLE;
        repeat (3) tick();
        nRST = 1;
        active_mode = MODE_I2C;
        repeat (3) tick();
        check(!busy && scl && sda && tx_empty && rx_empty, "reset releases bus and empties FIFOs");
        // First FIFO byte is the seven-bit address, followed by payload.
        tx_wdata = 32'h3C_A5_96_52;
        tx_wen = 1;
        tick();
        tx_wen = 0;
        tick();
        check(tx_count == 4, "bus write queues four actual FIFO bytes");
        en = 1;
        repeat (2) tick();
    endtask

    // All waits are bounded so a wedged controller produces a useful failure.
    task automatic scl_edge(input logic level, output bit ok);
        bit opposite_seen;
        ok = 0;
        opposite_seen = (scl != level);
        for (int i = 0; i < 8 * int'(div) + 32; i++) begin
            if (opposite_seen) break;
            tick();
            opposite_seen = (scl != level);
        end
        if (!opposite_seen) begin
            check(0, "SCL stuck before requested edge");
            return;
        end
        for (int i = 0; i < 8 * int'(div) + 32; i++) begin
            tick();
            if (scl == level) begin
                ok = 1;
                return;
            end
        end
        check(0, "timed out waiting for SCL edge");
    endtask
    task automatic receive_byte(output logic [7:0] value, output bit ok);
        for (int b = 7; b >= 0; b--) begin
            scl_edge(1, ok);
            if (!ok) return;
            value[b] = sda;
        end
    endtask
    task automatic slave_ack(output bit ok);
        scl_edge(0, ok);
        if (!ok) return;
        slave_sda = 0;
        scl_edge(1, ok);
        if (!ok) return;
        scl_edge(0, ok);
        slave_sda = 1;
    endtask

    task automatic transaction;
        bit began, ok, completed;
        logic [7:0] value;
        reset_dut();
        start = 1;
        tick();
        start = 0;
        began = 0;
        for (int i = 0; i < 64 * int'(div) + 32; i++) begin
            tick();
            if (scl && !sda) begin
                began = 1;
                break;
            end
        end
        check(began, "START must pull SDA low while SCL is high");
        if (began) begin
            receive_byte(value, ok);
            if (ok) check(value == {7'h52, !rwconfig}, "address and R/W bit are serialized MSB first");
            if (ok) slave_ack(ok);
            if (ok && rwconfig) begin
                for (int i = 0; i < 3; i++) begin
                    receive_byte(value, ok);
                    if (!ok) break;
                    check(value == ((i == 0) ? 8'h96 : (i == 1) ? 8'hA5 : 8'h3C), "TX FIFO payload reaches SDA");
                    slave_ack(ok);
                    if (!ok) break;
                end
            end else if (ok) begin
                value = 8'hA6;
                // Address ACK ended with SCL low; present each data bit there.
                for (int b = 7; b >= 0; b--) begin
                    slave_sda = value[b];
                    scl_edge(1, ok);
                    if (!ok) break;
                    scl_edge(0, ok);
                    if (!ok) break;
                end
                slave_sda = 1;
                if (ok) begin
                    scl_edge(1, ok);
                    if (ok) check(sda, "master NACKs final read byte");
                end
            end
            completed = 0;
            for (int i = 0; i < 64 * int'(div) + 32; i++) begin
                tick();
                if (!busy && scl && sda) begin
                    completed = 1;
                    break;
                end
            end
            check(completed, "transaction ends with STOP and idle bus");
            if (rwconfig) check(tx_empty, "write consumes address and three payload bytes");
            else begin
                check(rx_count == 1 && rx_read_valid_bytes == 1 && rx_rdata[7:0] == 8'hA6,
                    "received SDA byte is committed into real RX FIFO");
                rx_ren = 1;
                tick();
                rx_ren = 0;
                check(rx_empty, "software read drains RX FIFO");
            end
        end
        check(!fifo_error, "no FIFO overflow or underflow");
        abort = 1;
        repeat (2) tick();
        abort = 0;
        repeat (3) tick();
        check(!busy && scl && sda && !dp_status.tx_active && !dp_status.rx_active,
            "abort returns controller and datapath to idle");
    endtask

    initial begin
        for (int d = 0; d < 3; d++) begin
            div = (d == 0) ? 16'd2 : (d == 1) ? 16'd8 : 16'd16;
            for (int direction = 0; direction < 2; direction++) begin
                rwconfig = 1'(direction);
                transaction();
            end
        end
        if (failures != 0) $fatal(1, "I2C/datapath integration: %0d/%0d checks failed", failures, checks);
        $display("PASS I2C/datapath integration: %0d checks", checks);
        $finish;
    end
    initial begin
        #1000000;
        $fatal(1, "global I2C integration timeout");
    end
endmodule
