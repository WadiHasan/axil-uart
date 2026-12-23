// -----------------------------------------------------------------------------
// uart_tx.sv
// 8N1 UART transmitter. One bit lasts `div` clock cycles.
// -----------------------------------------------------------------------------
module uart_tx (
    input  logic        clk,
    input  logic        rst_n,
    input  logic [15:0] div,       // clocks per bit, >= 4 (clamped upstream)
    input  logic        start,     // pulse: load `data` and begin a frame
    input  logic [7:0]  data,
    output logic        busy,
    output logic        txd
);

    logic [9:0]  shreg;            // {stop, data[7:0], start}
    logic [3:0]  bit_idx;
    logic [15:0] baud_cnt;

    assign txd = busy ? shreg[0] : 1'b1;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            busy     <= 1'b0;
            shreg    <= '1;
            bit_idx  <= '0;
            baud_cnt <= '0;
        end else if (!busy) begin
            if (start) begin
                busy     <= 1'b1;
                shreg    <= {1'b1, data, 1'b0};
                bit_idx  <= '0;
                baud_cnt <= div - 1'b1;
            end
        end else if (baud_cnt == '0) begin
            if (bit_idx == 4'd9) begin
                busy <= 1'b0;                      // stop bit finished
            end else begin
                shreg    <= {1'b1, shreg[9:1]};
                bit_idx  <= bit_idx + 1'b1;
                baud_cnt <= div - 1'b1;
            end
        end else begin
            baud_cnt <= baud_cnt - 1'b1;
        end
    end

endmodule
