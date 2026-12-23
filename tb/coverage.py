"""Functional coverage model (cocotb-coverage)."""
from cocotb_coverage.coverage import CoverCross, CoverPoint, coverage_db

REGS = {0x00: "TXDATA", 0x04: "RXDATA", 0x08: "STATUS", 0x0C: "CTRL",
        0x10: "BAUD_DIV", 0x14: "IRQ_EN", 0x18: "IRQ_STATUS", 0x1C: "RX_THRESH"}
REG_BINS = list(REGS.values()) + ["UNMAPPED"]


def _reg_name(addr):
    return REGS.get(addr & ~0x3, "UNMAPPED")


def _byte_bin(b):
    if b == 0x00:
        return "zero"
    if b == 0xFF:
        return "all_ones"
    return "low" if b < 0x80 else "high"


def _baud_bin(div):
    if div < 4:
        return "clamped"
    if div == 4:
        return "minimum"
    if div < 16:
        return "small"
    if div < 64:
        return "medium"
    return "large"


def _level_bin(level, depth):
    if level == 0:
        return "empty"
    if level == 1:
        return "one"
    return "full" if level == depth else "partial"


@CoverPoint("uart.reg.op", xf=lambda op, addr: op, bins=["rd", "wr"])
@CoverPoint("uart.reg.addr", xf=lambda op, addr: _reg_name(addr), bins=REG_BINS)
@CoverCross("uart.reg.op_x_addr", items=["uart.reg.op", "uart.reg.addr"])
def sample_reg(op, addr):
    pass


@CoverPoint("uart.tx.byte", xf=_byte_bin, bins=["zero", "all_ones", "low", "high"])
def sample_tx_byte(b):
    pass


@CoverPoint("uart.rx.byte", xf=_byte_bin, bins=["zero", "all_ones", "low", "high"])
def sample_rx_byte(b):
    pass


@CoverPoint("uart.baud", xf=_baud_bin,
            bins=["clamped", "minimum", "small", "medium", "large"])
def sample_baud(div):
    pass


@CoverPoint("uart.rxfifo.level", xf=lambda lvl, depth: _level_bin(lvl, depth),
            bins=["empty", "one", "partial", "full"])
def sample_rx_level(lvl, depth):
    pass


EVENTS = ["tx_full_slverr", "ro_write_slverr", "partial_strobe", "rx_overrun",
          "frame_err", "false_start_rejected", "w1c_clear", "fifo_clear",
          "irq_tx_done", "irq_rx_thresh", "irq_overrun", "irq_frame_err",
          "axi_backpressure"]


@CoverPoint("uart.event", xf=lambda e: e, bins=EVENTS)
def sample_event(e):
    pass


def report(log, xml_path="coverage.xml"):
    coverage_db.report_coverage(log.info, bins=True)
    coverage_db.export_to_xml(filename=xml_path)
    top = coverage_db["uart"]
    return top.cover_percentage
