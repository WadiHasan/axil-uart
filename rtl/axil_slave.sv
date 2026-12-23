// -----------------------------------------------------------------------------
// axil_slave.sv
// Generic AXI4-Lite slave front-end.
//
// Converts AXI4-Lite transactions into a simple single-cycle register bus so any
// peripheral (UART today, the matrix accelerator later) can sit behind it.
//
//  * AW and W channels are accepted independently and in any order.
//  * One outstanding write and one outstanding read (standard for AXI4-Lite).
//  * The register block reports decode errors combinationally; they are
//    returned to the master as SLVERR.
//  * reg_rd_en fires exactly once per read handshake, so read side effects
//    (e.g. popping a FIFO) happen exactly once even if RREADY is stalled.
// -----------------------------------------------------------------------------
module axil_slave #(
    parameter int ADDR_W = 8,
    parameter int DATA_W = 32,
    localparam int STRB_W = DATA_W / 8
) (
    input  logic              clk,
    input  logic              rst_n,

    // AXI4-Lite write address channel
    input  logic [ADDR_W-1:0] s_axil_awaddr,
    input  logic [2:0]        s_axil_awprot,
    input  logic              s_axil_awvalid,
    output logic              s_axil_awready,
    // AXI4-Lite write data channel
    input  logic [DATA_W-1:0] s_axil_wdata,
    input  logic [STRB_W-1:0] s_axil_wstrb,
    input  logic              s_axil_wvalid,
    output logic              s_axil_wready,
    // AXI4-Lite write response channel
    output logic [1:0]        s_axil_bresp,
    output logic              s_axil_bvalid,
    input  logic              s_axil_bready,
    // AXI4-Lite read address channel
    input  logic [ADDR_W-1:0] s_axil_araddr,
    input  logic [2:0]        s_axil_arprot,
    input  logic              s_axil_arvalid,
    output logic              s_axil_arready,
    // AXI4-Lite read data channel
    output logic [DATA_W-1:0] s_axil_rdata,
    output logic [1:0]        s_axil_rresp,
    output logic              s_axil_rvalid,
    input  logic              s_axil_rready,

    // Simple register bus (to the peripheral)
    output logic              reg_wr_en,
    output logic [ADDR_W-1:0] reg_wr_addr,
    output logic [DATA_W-1:0] reg_wr_data,
    output logic [STRB_W-1:0] reg_wr_strb,
    input  logic              reg_wr_err,   // combinational, for reg_wr_addr
    output logic              reg_rd_en,
    output logic [ADDR_W-1:0] reg_rd_addr,
    input  logic [DATA_W-1:0] reg_rd_data,  // combinational, for reg_rd_addr
    input  logic              reg_rd_err    // combinational, for reg_rd_addr
);

    localparam logic [1:0] RESP_OKAY   = 2'b00;
    localparam logic [1:0] RESP_SLVERR = 2'b10;

    // ------------------------------------------------------------------ writes
    logic              aw_full, w_full;
    logic [ADDR_W-1:0] aw_addr_q;
    logic [DATA_W-1:0] w_data_q;
    logic [STRB_W-1:0] w_strb_q;

    assign s_axil_awready = !aw_full;
    assign s_axil_wready  = !w_full;

    // Perform the register write once both halves have arrived and the
    // previous response has been accepted.
    wire do_write = aw_full && w_full && !s_axil_bvalid;

    assign reg_wr_en   = do_write;
    assign reg_wr_addr = aw_addr_q;
    assign reg_wr_data = w_data_q;
    assign reg_wr_strb = w_strb_q;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            aw_full       <= 1'b0;
            w_full        <= 1'b0;
            aw_addr_q     <= '0;
            w_data_q      <= '0;
            w_strb_q      <= '0;
            s_axil_bvalid <= 1'b0;
            s_axil_bresp  <= RESP_OKAY;
        end else begin
            if (s_axil_awvalid && s_axil_awready) begin
                aw_full   <= 1'b1;
                aw_addr_q <= s_axil_awaddr;
            end
            if (s_axil_wvalid && s_axil_wready) begin
                w_full   <= 1'b1;
                w_data_q <= s_axil_wdata;
                w_strb_q <= s_axil_wstrb;
            end
            if (do_write) begin
                aw_full       <= 1'b0;
                w_full        <= 1'b0;
                s_axil_bvalid <= 1'b1;
                s_axil_bresp  <= reg_wr_err ? RESP_SLVERR : RESP_OKAY;
            end else if (s_axil_bvalid && s_axil_bready) begin
                s_axil_bvalid <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------- reads
    assign s_axil_arready = !s_axil_rvalid;
    assign reg_rd_en      = s_axil_arvalid && s_axil_arready;
    assign reg_rd_addr    = s_axil_araddr;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            s_axil_rvalid <= 1'b0;
            s_axil_rdata  <= '0;
            s_axil_rresp  <= RESP_OKAY;
        end else if (reg_rd_en) begin
            s_axil_rvalid <= 1'b1;
            s_axil_rdata  <= reg_rd_err ? '0 : reg_rd_data;
            s_axil_rresp  <= reg_rd_err ? RESP_SLVERR : RESP_OKAY;
        end else if (s_axil_rvalid && s_axil_rready) begin
            s_axil_rvalid <= 1'b0;
        end
    end

    // AxPROT is accepted but not used by this peripheral.
    logic unused_prot;
    assign unused_prot = ^{s_axil_awprot, s_axil_arprot};

endmodule
