// -----------------------------------------------------------------------------
// axil_uart.sv
// AXI4-Lite UART peripheral: register file, TX/RX FIFOs, interrupts.
//
// Register map (32-bit registers, byte addresses)
//   0x00 TXDATA     W    [7:0] byte to send. SLVERR if the TX FIFO is full.
//   0x04 RXDATA     R    [7:0] received byte (pops RX FIFO); [31] = RX empty.
//   0x08 STATUS     R    [0] TX_FULL [1] TX_EMPTY [2] RX_FULL [3] RX_EMPTY
//                        [4] TX_BUSY [12:8] TX_LEVEL [20:16] RX_LEVEL
//   0x0C CTRL       RW   [0] TX_EN [1] RX_EN [2] LOOPBACK
//                        [3] TX_FIFO_CLR [4] RX_FIFO_CLR (self-clearing)
//   0x10 BAUD_DIV   RW   [15:0] clocks per bit (values < 4 behave as 4)
//   0x14 IRQ_EN     RW   [3:0] interrupt enables
//   0x18 IRQ_STATUS R/W1C[0] TX_DONE    (level: TX FIFO empty and idle)
//                        [1] RX_THRESH  (level: RX_LEVEL >= RX_THRESH)
//                        [2] RX_OVERRUN (sticky, write 1 to clear)
//                        [3] FRAME_ERR  (sticky, write 1 to clear)
//   0x1C RX_THRESH  RW   [4:0] RX interrupt threshold (0 behaves as 1)
// Writes to read-only registers and accesses to unmapped addresses -> SLVERR.
// -----------------------------------------------------------------------------
module axil_uart #(
    parameter int ADDR_W     = 8,
    parameter int FIFO_DEPTH = 16,
    localparam int DATA_W    = 32,
    localparam int STRB_W    = DATA_W / 8,
    localparam int LVL_W     = $clog2(FIFO_DEPTH) + 1
) (
    input  logic              clk,
    input  logic              rst_n,

    input  logic [ADDR_W-1:0] s_axil_awaddr,
    input  logic [2:0]        s_axil_awprot,
    input  logic              s_axil_awvalid,
    output logic              s_axil_awready,
    input  logic [DATA_W-1:0] s_axil_wdata,
    input  logic [STRB_W-1:0] s_axil_wstrb,
    input  logic              s_axil_wvalid,
    output logic              s_axil_wready,
    output logic [1:0]        s_axil_bresp,
    output logic              s_axil_bvalid,
    input  logic              s_axil_bready,
    input  logic [ADDR_W-1:0] s_axil_araddr,
    input  logic [2:0]        s_axil_arprot,
    input  logic              s_axil_arvalid,
    output logic              s_axil_arready,
    output logic [DATA_W-1:0] s_axil_rdata,
    output logic [1:0]        s_axil_rresp,
    output logic              s_axil_rvalid,
    input  logic              s_axil_rready,

    input  logic              uart_rxd,
    output logic              uart_txd,
    output logic              irq
);

    // Register offsets (word index = addr[ADDR_W-1:2])
    localparam logic [5:0] A_TXDATA = 6'h00, A_RXDATA = 6'h01, A_STATUS = 6'h02,
                           A_CTRL   = 6'h03, A_BAUD   = 6'h04, A_IRQ_EN = 6'h05,
                           A_IRQ_ST = 6'h06, A_THRESH = 6'h07;

    // ------------------------------------------------------------- bus bridge
    logic              reg_wr_en, reg_rd_en, reg_wr_err, reg_rd_err;
    logic [ADDR_W-1:0] reg_wr_addr, reg_rd_addr;
    logic [DATA_W-1:0] reg_wr_data, reg_rd_data;
    logic [STRB_W-1:0] reg_wr_strb;

    axil_slave #(.ADDR_W(ADDR_W), .DATA_W(DATA_W)) u_axil (
        .clk, .rst_n,
        .s_axil_awaddr, .s_axil_awprot, .s_axil_awvalid, .s_axil_awready,
        .s_axil_wdata,  .s_axil_wstrb,  .s_axil_wvalid,  .s_axil_wready,
        .s_axil_bresp,  .s_axil_bvalid, .s_axil_bready,
        .s_axil_araddr, .s_axil_arprot, .s_axil_arvalid, .s_axil_arready,
        .s_axil_rdata,  .s_axil_rresp,  .s_axil_rvalid,  .s_axil_rready,
        .reg_wr_en, .reg_wr_addr, .reg_wr_data, .reg_wr_strb, .reg_wr_err,
        .reg_rd_en, .reg_rd_addr, .reg_rd_data, .reg_rd_err
    );

    wire [5:0] wr_idx = reg_wr_addr[ADDR_W-1:2];
    wire [5:0] rd_idx = reg_rd_addr[ADDR_W-1:2];

    // -------------------------------------------------------------- registers
    logic        tx_en, rx_en, loopback;
    logic [15:0] baud_div;
    logic [3:0]  irq_en;
    logic        st_overrun, st_frame;
    logic [4:0]  rx_thresh;

    // FIFO / datapath signals
    logic             txf_full, txf_empty, rxf_full, rxf_empty;
    logic [LVL_W-1:0] txf_count, rxf_count;
    logic [7:0]       txf_rdata, rxf_rdata;
    logic             txf_clr, rxf_clr;
    logic             tx_busy, tx_start, txd_int, rx_line;
    logic             rx_valid, rx_frame_err, rx_false_start;
    logic [7:0]       rx_data;

    // Byte-lane helper: apply write strobes to a 32-bit register
    function automatic logic [31:0] apply_strb(input logic [31:0] old,
                                               input logic [31:0] wdata,
                                               input logic [3:0]  strb);
        for (int i = 0; i < 4; i++)
            apply_strb[i*8 +: 8] = strb[i] ? wdata[i*8 +: 8] : old[i*8 +: 8];
    endfunction

    // Decode errors (combinational, consumed by the bridge)
    always_comb begin
        unique case (wr_idx)
            A_TXDATA:                     reg_wr_err = txf_full || !reg_wr_strb[0];
            A_CTRL, A_BAUD, A_IRQ_EN,
            A_IRQ_ST, A_THRESH:           reg_wr_err = 1'b0;
            default:                      reg_wr_err = 1'b1;   // RO or unmapped
        endcase
        reg_rd_err = (rd_idx > A_THRESH);
    end

    wire wr_ok     = reg_wr_en && !reg_wr_err;
    wire [31:0] baud_next = apply_strb({16'h0, baud_div}, reg_wr_data, reg_wr_strb);
    wire txf_push  = wr_ok && (wr_idx == A_TXDATA);
    wire rxf_pop   = reg_rd_en && (rd_idx == A_RXDATA) && !rxf_empty;

    // Interrupt status
    wire        lvl_tx_done   = txf_empty && !tx_busy;
    wire [4:0]  thresh_eff    = (rx_thresh == '0) ? 5'd1 : rx_thresh;
    wire        lvl_rx_thresh = (rxf_count >= LVL_W'(thresh_eff));
    wire [3:0]  irq_status    = {st_frame, st_overrun, lvl_rx_thresh, lvl_tx_done};

    wire        rx_push       = rx_valid && rx_en && !rxf_full;
    wire        rx_overrun    = rx_valid && rx_en &&  rxf_full;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            tx_en      <= 1'b1;
            rx_en      <= 1'b1;
            loopback   <= 1'b0;
            baud_div   <= 16'd868;               // 115200 baud at 100 MHz
            irq_en     <= '0;
            st_overrun <= 1'b0;
            st_frame   <= 1'b0;
            rx_thresh  <= 5'd1;
            txf_clr    <= 1'b0;
            rxf_clr    <= 1'b0;
            irq        <= 1'b0;
        end else begin
            txf_clr <= 1'b0;
            rxf_clr <= 1'b0;

            // Sticky status bits: set by hardware, cleared by W1C
            if (rx_overrun)   st_overrun <= 1'b1;
            if (rx_frame_err && rx_en) st_frame <= 1'b1;

            if (wr_ok) begin
                unique case (wr_idx)
                    A_CTRL: if (reg_wr_strb[0]) begin
                        tx_en    <= reg_wr_data[0];
                        rx_en    <= reg_wr_data[1];
                        loopback <= reg_wr_data[2];
                        txf_clr  <= reg_wr_data[3];
                        rxf_clr  <= reg_wr_data[4];
                    end
                    A_BAUD:   baud_div  <= baud_next[15:0];
                    A_IRQ_EN: if (reg_wr_strb[0]) irq_en    <= reg_wr_data[3:0];
                    A_THRESH: if (reg_wr_strb[0]) rx_thresh <= reg_wr_data[4:0];
                    A_IRQ_ST: if (reg_wr_strb[0]) begin
                        // W1C wins over a same-cycle set only if no new event
                        if (reg_wr_data[2] && !rx_overrun)            st_overrun <= 1'b0;
                        if (reg_wr_data[3] && !(rx_frame_err && rx_en)) st_frame <= 1'b0;
                    end
                    default: ;
                endcase
            end

            irq <= |(irq_status & irq_en);
        end
    end

    // Read mux (combinational; the bridge registers it)
    always_comb begin
        reg_rd_data = '0;
        unique case (rd_idx)
            A_TXDATA: reg_rd_data = '0;
            A_RXDATA: reg_rd_data = rxf_empty ? 32'h8000_0000 : {24'h0, rxf_rdata};
            A_STATUS: begin
                reg_rd_data[0]     = txf_full;
                reg_rd_data[1]     = txf_empty;
                reg_rd_data[2]     = rxf_full;
                reg_rd_data[3]     = rxf_empty;
                reg_rd_data[4]     = tx_busy;
                reg_rd_data[12:8]  = 5'(txf_count);
                reg_rd_data[20:16] = 5'(rxf_count);
            end
            A_CTRL:   reg_rd_data = {29'h0, loopback, rx_en, tx_en};
            A_BAUD:   reg_rd_data = {16'h0, baud_div};
            A_IRQ_EN: reg_rd_data = {28'h0, irq_en};
            A_IRQ_ST: reg_rd_data = {28'h0, irq_status};
            A_THRESH: reg_rd_data = {27'h0, rx_thresh};
            default:  reg_rd_data = '0;
        endcase
    end

    // ---------------------------------------------------------------- datapath
    wire [15:0] div_eff = (baud_div < 16'd4) ? 16'd4 : baud_div;

    sync_fifo #(.WIDTH(8), .DEPTH(FIFO_DEPTH)) u_txf (
        .clk, .rst_n, .clr(txf_clr),
        .wr_en(txf_push), .wr_data(reg_wr_data[7:0]),
        .rd_en(tx_start), .rd_data(txf_rdata),
        .full(txf_full), .empty(txf_empty), .count(txf_count)
    );

    sync_fifo #(.WIDTH(8), .DEPTH(FIFO_DEPTH)) u_rxf (
        .clk, .rst_n, .clr(rxf_clr),
        .wr_en(rx_push), .wr_data(rx_data),
        .rd_en(rxf_pop), .rd_data(rxf_rdata),
        .full(rxf_full), .empty(rxf_empty), .count(rxf_count)
    );

    assign tx_start = tx_en && !tx_busy && !txf_empty;

    uart_tx u_tx (
        .clk, .rst_n, .div(div_eff),
        .start(tx_start), .data(txf_rdata),
        .busy(tx_busy), .txd(txd_int)
    );

    assign rx_line  = loopback ? txd_int : uart_rxd;
    assign uart_txd = loopback ? 1'b1    : txd_int;

    uart_rx u_rx (
        .clk, .rst_n, .div(div_eff), .rxd(rx_line),
        .valid(rx_valid), .data(rx_data),
        .frame_err(rx_frame_err), .false_start(rx_false_start)
    );

endmodule
