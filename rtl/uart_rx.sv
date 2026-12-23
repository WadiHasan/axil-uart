// -----------------------------------------------------------------------------
// uart_rx.sv
// 8N1 UART receiver with a 2-flop synchronizer, mid-bit sampling,
// false-start (glitch) rejection and framing-error detection.
// -----------------------------------------------------------------------------
module uart_rx (
    input  logic        clk,
    input  logic        rst_n,
    input  logic [15:0] div,          // clocks per bit, >= 4 (clamped upstream)
    input  logic        rxd,          // asynchronous serial input
    output logic        valid,        // pulse: `data` holds a received byte
    output logic [7:0]  data,
    output logic        frame_err,    // pulse: stop bit was 0, byte dropped
    output logic        false_start   // pulse: start bit was a glitch
);

    typedef enum logic [1:0] {IDLE, START, DATA, STOP} state_t;
    state_t state;

    logic        rx_s1, rx_s2;
    logic [15:0] cnt;
    logic [2:0]  bit_idx;
    logic [7:0]  shreg;

    // Two-flop synchronizer (idle line is high)
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rx_s1 <= 1'b1;
            rx_s2 <= 1'b1;
        end else begin
            rx_s1 <= rxd;
            rx_s2 <= rx_s1;
        end
    end

    always_ff @(posedge clk) begin
        valid       <= 1'b0;
        frame_err   <= 1'b0;
        false_start <= 1'b0;
        if (!rst_n) begin
            state   <= IDLE;
            cnt     <= '0;
            bit_idx <= '0;
            shreg   <= '0;
            data    <= '0;
        end else begin
            case (state)
                IDLE: if (!rx_s2) begin
                    state <= START;
                    cnt   <= (div >> 1) - 1'b1;      // move to the bit centre
                end
                START: if (cnt == '0) begin
                    if (!rx_s2) begin
                        state   <= DATA;
                        cnt     <= div - 1'b1;
                        bit_idx <= '0;
                    end else begin
                        state       <= IDLE;           // glitch, not a start bit
                        false_start <= 1'b1;
                    end
                end else begin
                    cnt <= cnt - 1'b1;
                end
                DATA: if (cnt == '0) begin
                    shreg <= {rx_s2, shreg[7:1]};      // LSB first
                    cnt   <= div - 1'b1;
                    if (bit_idx == 3'd7) state <= STOP;
                    else                 bit_idx <= bit_idx + 1'b1;
                end else begin
                    cnt <= cnt - 1'b1;
                end
                STOP: if (cnt == '0) begin
                    state <= IDLE;
                    if (rx_s2) begin
                        valid <= 1'b1;
                        data  <= shreg;
                    end else begin
                        frame_err <= 1'b1;
                    end
                end else begin
                    cnt <= cnt - 1'b1;
                end
                default: state <= IDLE;
            endcase
        end
    end

endmodule
