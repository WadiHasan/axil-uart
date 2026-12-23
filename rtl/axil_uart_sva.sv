// -----------------------------------------------------------------------------
// axil_uart_sva.sv
// SystemVerilog Assertions, attached to the design with `bind` so the RTL stays
// clean. Compiled only for simulation (Verilator --assert).
// -----------------------------------------------------------------------------

// AXI4-Lite protocol rules on the slave bridge
module axil_slave_sva (
    input logic        clk, rst_n,
    input logic        s_axil_awvalid, s_axil_awready,
    input logic        s_axil_wvalid,  s_axil_wready,
    input logic        s_axil_bvalid,  s_axil_bready,
    input logic [1:0]  s_axil_bresp,
    input logic        s_axil_arvalid, s_axil_arready,
    input logic        s_axil_rvalid,  s_axil_rready,
    input logic [31:0] s_axil_rdata,
    input logic [1:0]  s_axil_rresp,
    input logic        reg_wr_en, reg_rd_en
);

    // Slave obligations: a response, once offered, is held stable until taken
    a_bvalid_hold: assert property (@(posedge clk) disable iff (!rst_n) s_axil_bvalid && !s_axil_bready |=> s_axil_bvalid && $stable(s_axil_bresp))
        else $error("BVALID dropped or BRESP changed before BREADY");
    a_rvalid_hold: assert property (@(posedge clk) disable iff (!rst_n) s_axil_rvalid && !s_axil_rready |=> s_axil_rvalid && $stable(s_axil_rdata) && $stable(s_axil_rresp))
        else $error("RVALID dropped or RDATA/RRESP changed before RREADY");

    // Every response is caused by exactly one register access
    a_b_after_write: assert property (@(posedge clk) disable iff (!rst_n) $rose(s_axil_bvalid) |-> $past(reg_wr_en))
        else $error("Write response without a register write");
    a_r_after_read:  assert property (@(posedge clk) disable iff (!rst_n) $rose(s_axil_rvalid) |-> $past(reg_rd_en))
        else $error("Read response without a register read");
    a_wr_one_shot:   assert property (@(posedge clk) disable iff (!rst_n) reg_wr_en |=> !reg_wr_en)
        else $error("Register write fired twice for one transaction");
    a_no_rd_while_busy: assert property (@(posedge clk) disable iff (!rst_n) s_axil_rvalid |-> !reg_rd_en)
        else $error("New read accepted while previous data not yet taken");

    // Legal response codes only (OKAY or SLVERR)
    a_bresp_legal: assert property (@(posedge clk) disable iff (!rst_n) s_axil_bvalid |-> s_axil_bresp inside {2'b00, 2'b10});
    a_rresp_legal: assert property (@(posedge clk) disable iff (!rst_n) s_axil_rvalid |-> s_axil_rresp inside {2'b00, 2'b10});
endmodule

// FIFO invariants
module sync_fifo_sva #(parameter int DEPTH = 16, parameter int CNT_W = 5) (
    input logic             clk, rst_n,
    input logic             full, empty,
    input logic [CNT_W-1:0] count
);

    a_count_range: assert property (@(posedge clk) disable iff (!rst_n) count <= CNT_W'(DEPTH))  else $error("FIFO count out of range");
    a_full_flag:   assert property (@(posedge clk) disable iff (!rst_n) full  == (count == CNT_W'(DEPTH)));
    a_empty_flag:  assert property (@(posedge clk) disable iff (!rst_n) empty == (count == '0));
    a_not_both:    assert property (@(posedge clk) disable iff (!rst_n) !(full && empty));
endmodule

// Peripheral-level checks
module axil_uart_sva (
    input logic       clk, rst_n,
    input logic       irq, tx_busy, txd_int,
    input logic [3:0] irq_status, irq_en
);

    a_irq_correct: assert property (@(posedge clk) disable iff (!rst_n) 1'b1 |=> irq == $past(|(irq_status & irq_en)))
        else $error("IRQ output does not match enabled status");
    a_tx_idle_high: assert property (@(posedge clk) disable iff (!rst_n) !tx_busy |-> txd_int)
        else $error("TX line not idle-high while transmitter idle");
endmodule

bind axil_slave axil_slave_sva u_axil_sva (.*);
bind sync_fifo  sync_fifo_sva #(.DEPTH(DEPTH), .CNT_W(CNT_W)) u_fifo_sva (.*);
bind axil_uart  axil_uart_sva u_uart_sva (.*);
