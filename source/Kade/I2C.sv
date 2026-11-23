module I2C #( 
    CLKDIV_BITS = 16
) (
    input logic clk,
    input logic n_rst,
    input logic rwconfig, // read/write mode. 1 is write, 0 is read
    input logic addr_config,
    input logic en,
    input logic start,
    input logic abort,
    input logic [CLKDIV_BITS-1:0] div,
    input logic scl_in,
    input logic read_done,
    input usi_datapath_pkg::dp_status_t dp_in, 
    output usi_datapath_pkg::dp_cmd_t dp_out, //this is SDA control....
    output logic scl, // this is SCL control. This could be added to datapath later...
    output logic i2c_busy
);

    localparam sys_clk = 150000; // MHz
    logic div_clk;
    logic addr_ack, next_addr_ack;


    typedef enum logic [3:0] {
        IDLE,
        RSET,
        START,
        ADDR,
        RWBIT,
        ACK,
        STOP,
        DATA,
        COMMIT_DATA,
        CLEAR,
        LOAD_DATA,
        LOAD_ADDR,
        CLEAR_ACK,
        START_SHIFT,
        LOAD_RWBIT,
        LOAD_ACK
    } state_t;

    logic bcount_clr, bcount_en, count_sig;
    logic scl_en, scl_clr;
    logic [3:0] broll, count_out;

    flexCounter #(
        .SIZE(CLKDIV_BITS)
    ) clkDiv(
        .clk(clk),
        .n_rst(n_rst),
        .rollover_val(div),
        .clear(scl_clr),
        .count_enable(scl_en),
        .count_out(),
        .rollover_flag(div_clk)
    );

    flexCounter #(
        .SIZE(4)
    ) bitCount(
        .clk(clk),
        .n_rst(n_rst),
        .rollover_val(broll),
        .clear(bcount_clr),
        .count_enable(bcount_en),
        .count_out(count_out),
        .rollover_flag(count_sig)
    );

    state_t state, next_state;
    logic next_scl;
    //logic bcount_en;

    always_ff @(posedge clk, negedge n_rst) begin
        if(!n_rst) begin
            state <= IDLE;
            scl <= 1'b1;
            addr_ack <= 1'b0;
        end else begin
            state <= next_state;
            scl <= next_scl;
            addr_ack <= next_addr_ack;
        end
    end

    task automatic tx_push(
        input logic [7:0] data,
        input logic from_fifo,
        input logic en_shift,
        input logic [4:0] bit_length,
        input logic tx_load
    );
        dp_out.tx_load = tx_load;
        dp_out.tx_from_fifo = from_fifo;
        dp_out.tx_immediate = {8'h00, data};
        dp_out.tx_shift = en_shift;
        dp_out.bit_length = bit_length;
    endtask

    task automatic rx_config(
        input logic rbegin,
        input logic sample,
        input logic commit,
        input logic discard
    );
        dp_out.lsb_first = 1'b0; //assume always msb for this???
        dp_out.rx_begin = rbegin;
        dp_out.rx_sample = sample;
        dp_out.rx_commit = commit;
        dp_out.rx_discard = discard;
    endtask

    task automatic set_counters(
        input logic scl_c,
        input logic scl_enable,
        input logic bcount_c,
        input logic bcount_enable
    );
        scl_clr = scl_c;
        scl_en = scl_enable;
        bcount_clr = bcount_c;
        bcount_en = bcount_enable;
    endtask

    always_comb begin : FSM
        //bcount_en = 1'b0;
        //scl_en = 1'b1;
        rx_config(1'b0, 1'b0, 1'b0, 1'b0); // rx active but continually clearing to be free for later reads
        tx_push(8'd1, 1'b0, 1'b0, 5'd8, 1'b0);
        set_counters(1'b0, 1'b1, 1'b1, div_clk && !scl); // default is scl on, data counter off
        next_scl = scl_in ? (div_clk ? !scl : scl) : 1'b0;
        broll = 4'd8; // default for byte package
        next_state = state;
        i2c_busy = 1'b1;
        next_addr_ack = addr_ack;
        case(state) 
            IDLE: begin
                // I2C idle state is 1 for SDA and SCL
                //tx_push(8'd1, 1'b0, 1'b1, 5'd8, 1'b0);
                next_scl = 1'b1; //SCL
                i2c_busy = 1'b0;
                next_state = start ? START : IDLE;
            end
            START: begin
                tx_push(8'd0, 1'b0, 1'b0, 5'd1, 1'b1); //push 0 to sr
                next_scl = 1'b1; // keep scl high to activate start bit
                if(div_clk) begin
                    set_counters(1'b0, 1'b1, 1'b0, 1'b1);
                end
                next_state = dp_in.tx_load_done ? START_SHIFT : state;
            end
            START_SHIFT: begin
                next_scl = 1'b0;
                if(div_clk) begin
                    set_counters(1'b0, 1'b1, 1'b0, 1'b1);
                    tx_push(8'd0, 1'b0, 1'b1, 5'd1, 1'b0); // shift out 0
                end
                next_state = div_clk ? LOAD_ADDR : state;
            end
            LOAD_ADDR: begin
                tx_push(8'd0, 1'b1, 1'b0, 5'd7, 1'b1); // load addr
                next_state = dp_in.tx_load_done ? ADDR : state;
            end
            ADDR: begin
                set_counters(1'b0, 1'b1, 1'b0, div_clk && !scl); // enable bit counter for address
                broll = addr_config ? 4'd7 : 4'd10; // 1 for 7-bit, 0 for 10-bit
                if(div_clk && scl) begin
                    tx_push(8'hFF, 1'b0, 1'b1, 5'd7, 1'b0); // shift from sr (no from fifo)
                end
                next_state = count_sig ? LOAD_RWBIT : state;
            end
            LOAD_RWBIT: begin
                if(rwconfig) begin // writing/sending
                    tx_push(8'd0, 1'b0, 1'b0, 5'd1, 1'b1);
                end else begin // reading
                    tx_push(8'd1, 1'b0, 1'b0, 5'd1, 1'b1);
                end
                next_state = dp_in.tx_load_done ? RWBIT : state;
            end
            RWBIT: begin
                if(div_clk && scl) begin
                    if(rwconfig) begin // writing/sending
                        tx_push(8'd0, 1'b0, 1'b1, 5'd1, 1'b0); // shift from sr
                    end else begin // reading
                        tx_push(8'd1, 1'b0, 1'b1, 5'd1, 1'b0);
                    end
                end
                next_state = div_clk && !scl ? RSET : state; // for writes, we need to read for peripheral ack
                next_addr_ack = 1'b1;
            end
            RSET: begin //setup to read the ack bit. this is for writes only
                tx_push(8'd1, 1'b0, 1'b0, 5'd8, 1'b0);  
                rx_config(1'b1, 1'b0, 1'b0, 1'b0);
                next_scl = 1'b1;
                set_counters(1'b0, 1'b1, 1'b0, 1'b0);
                next_state = dp_in.rx_begin_failed ? state : dp_in.rx_begin_done ? ACK : state;
            end
            LOAD_ACK: begin //setup to write the ack bit. this is for read mode
                tx_push(8'd0, 1'b0, 1'b0, 5'd8, 1'b1);  
                rx_config(1'b0, 1'b0, 1'b0, 1'b0);
                next_scl = 1'b1;
                set_counters(1'b0, 1'b1, 1'b0, 1'b0);
                next_state = dp_in.tx_load_done ? ACK : state;
            end
            ACK: begin 
                next_state = state;
                if(rwconfig || addr_ack) begin // write mode (reading for ack bit from slave) or addr ack
                    if(div_clk && !scl) begin // proper acknolwedge is a pull down
                        //rx_config(1'b0, 1'b1, 1'b0, 1'b0); 
                        set_counters(1'b0, 1'b1, 1'b0, div_clk && !scl);
                        next_state = (!dp_in.rx_byte[0]) ? CLEAR_ACK : STOP;
                        next_addr_ack = 1'b0;
                    end
                end else begin
                    if(div_clk && scl) begin // proper acknolwedge is a pull down
                        tx_push(8'd0, 1'b0, 1'b1, 5'd1, 1'b0);  // now push the loaded ack bit
                        set_counters(1'b0, 1'b1, 1'b0, div_clk && !scl);
                        next_state = DATA;
                    end
                end
            end
            CLEAR_ACK: begin
                rx_config(1'b0, 1'b0, 1'b0, 1'b1); 
                next_state = rwconfig ? LOAD_DATA : COMMIT_DATA;
            end
            COMMIT_DATA: begin
                rx_config(1'b0, 1'b0, 1'b1, 1'b0); 
                next_state = dp_in.rx_commit_done ? read_done ? STOP : LOAD_ACK : state;
            end
            LOAD_DATA: begin
                tx_push(8'd0, 1'b1, 1'b0, 5'd8, 1'b1); 
                next_state = dp_in.tx_load_done ? DATA : state;
            end
            DATA: begin
                set_counters(1'b0, 1'b1, 1'b0, div_clk && !scl); // enable bit counter for data
                next_state = state;
                if(rwconfig) begin // write mode
                    if(count_out < 4'd8 && div_clk && scl) begin
                        tx_push(8'd1, 1'b0, 1'b1, 5'd1, 1'b0);  
                    end
                    else if(div_clk && !scl) begin
                        next_state = count_sig ? RSET : state;
                    end
                end else begin // read mode
                    next_scl = dp_in.rx_fifo_ready ? next_scl : 1'b0;
                    if(count_out < 4'd8 && div_clk && !scl) begin
                        rx_config(1'b0, 1'b1, 1'b0, 1'b0);
                    end
                    else if(div_clk && !scl) begin
                        next_state = count_sig ? COMMIT_DATA : state;
                    end
                end
            end
            NACK: begin
                tx_push(8'd1, 1'b0, 1'b0, 5'd1, 1'b1); 
                next_state = dp_in.tx_load_done ? STOP : state;
            end
            STOP: begin
                tx_push(8'd0, 1'b0, 1'b1, 5'd1, 1'b0); 
                next_scl = 1'b1; // have scl be high and keep SDA low until next state to IDLE
                next_state = !dp_in.rx_byte[0] && scl ? IDLE : state;
            end
            CLEAR: begin
                rx_config(1'b0, 1'b0, 1'b0, 1'b1); 
                next_state = IDLE;
            end
        endcase

        next_state = abort ? CLEAR : next_state;
        next_state = en ? next_state : IDLE;
    end
endmodule