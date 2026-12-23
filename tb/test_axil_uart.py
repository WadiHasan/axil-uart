"""cocotb testbench for the AXI4-Lite UART peripheral.

Every test runs with SystemVerilog assertions active (Verilator --assert); any
assertion failure stops the simulation and fails the test.
"""
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge
from cocotbext.axi import AxiLiteBus, AxiLiteMaster, AxiResp

import coverage as cov
from uart_bfm import UartDriver, UartMonitor

TXDATA, RXDATA, STATUS, CTRL = 0x00, 0x04, 0x08, 0x0C
BAUD_DIV, IRQ_EN, IRQ_STATUS, RX_THRESH = 0x10, 0x14, 0x18, 0x1C
DEPTH = 16
SEED = 2026


# ----------------------------------------------------------------------------
# Environment
# ----------------------------------------------------------------------------
class Env:
    def __init__(self, dut):
        self.dut = dut
        self.log = dut._log
        self.axil = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"),
                                  dut.clk, dut.rst_n, reset_active_level=False)
        self.drv = UartDriver(dut.uart_rxd, dut.clk)
        self.mon = UartMonitor(dut.uart_txd, dut.clk, dut._log)
        self.div = 868

    async def start(self):
        cocotb.start_soon(Clock(self.dut.clk, 10, units="ns").start())
        self.dut.rst_n.value = 0
        await ClockCycles(self.dut.clk, 5)
        self.dut.rst_n.value = 1
        await ClockCycles(self.dut.clk, 2)

    # ---- register access (with coverage sampling) ----
    async def write(self, addr, value, nbytes=4, offset=0):
        data = (value >> (8 * offset)).to_bytes(4, "little")[:nbytes]
        resp = await self.axil.write(addr + offset, data)
        cov.sample_reg("wr", addr)
        if nbytes < 4:
            cov.sample_event("partial_strobe")
        return resp.resp

    async def read(self, addr):
        resp = await self.axil.read(addr, 4)
        cov.sample_reg("rd", addr)
        return int.from_bytes(resp.data, "little"), resp.resp

    async def write_ok(self, addr, value):
        resp = await self.write(addr, value)
        assert resp == AxiResp.OKAY, f"write 0x{addr:02x} got {resp}"

    async def read_ok(self, addr):
        val, resp = await self.read(addr)
        assert resp == AxiResp.OKAY, f"read 0x{addr:02x} got {resp}"
        return val

    async def set_baud(self, div):
        await self.write_ok(BAUD_DIV, div)
        cov.sample_baud(div)
        eff = max(div, 4)
        self.div = self.drv.div = self.mon.div = eff

    async def rx_level(self):
        return (await self.read_ok(STATUS) >> 16) & 0x1F

    async def wait_tx_idle(self):
        while True:
            st = await self.read_ok(STATUS)
            if (st & 0x2) and not (st & 0x10):      # TX_EMPTY and not TX_BUSY
                return
            await ClockCycles(self.dut.clk, self.div)

    def random_pauses(self, prob=0.3):
        """Random VALID/READY stalls on every AXI channel."""
        def gen():
            while True:
                yield random.random() < prob
        for ch in (self.axil.write_if.aw_channel, self.axil.write_if.w_channel,
                   self.axil.write_if.b_channel, self.axil.read_if.ar_channel,
                   self.axil.read_if.r_channel):
            ch.set_pause_generator(gen())
        cov.sample_event("axi_backpressure")


async def setup(dut):
    random.seed(SEED)
    env = Env(dut)
    await env.start()
    return env


def rand_byte():
    """Random byte biased toward the corner values 0x00 and 0xFF."""
    r = random.random()
    if r < 0.1:
        return 0x00
    if r < 0.2:
        return 0xFF
    return random.randint(0, 255)


# ----------------------------------------------------------------------------
# Tests
# ----------------------------------------------------------------------------
@cocotb.test()
async def test_reset_values(dut):
    """All registers come out of reset with documented values."""
    env = await setup(dut)
    expected = {STATUS: 0x0000_000A, CTRL: 0x3, BAUD_DIV: 868,
                IRQ_EN: 0x0, IRQ_STATUS: 0x1, RX_THRESH: 0x1, RXDATA: 0x8000_0000}
    for addr, exp in expected.items():
        val = await env.read_ok(addr)
        assert val == exp, f"reset 0x{addr:02x}: got 0x{val:08x}, expected 0x{exp:08x}"
    assert dut.irq.value == 0
    assert dut.uart_txd.value == 1


@cocotb.test()
async def test_register_random(dut):
    """Constrained-random register traffic checked against a reference model,
    including byte strobes, read-only/unmapped SLVERR and AXI backpressure."""
    env = await setup(dut)
    await env.write_ok(CTRL, 0x0)                  # keep the datapath quiet
    env.random_pauses()

    # Reference model of the RW registers: (mask, reset, needs strb[0] only)
    model = {CTRL: 0x0, BAUD_DIV: 868, IRQ_EN: 0x0, RX_THRESH: 0x1}
    masks = {CTRL: 0x7, BAUD_DIV: 0xFFFF, IRQ_EN: 0xF, RX_THRESH: 0x1F}

    for _ in range(300):
        kind = random.random()
        if kind < 0.45:                            # write an RW register
            addr = random.choice(list(model))
            value = random.getrandbits(32)
            if addr == CTRL:
                value &= ~0x18                     # FIFO-clear bits tested elsewhere
            nbytes, offset = random.choice([(4, 0), (1, 0), (1, 1), (2, 0), (2, 2), (1, 3)])
            resp = await env.write(addr, value, nbytes, offset)
            assert resp == AxiResp.OKAY
            old = model[addr]
            new = old
            for lane in range(offset, offset + nbytes):
                lane_mask = 0xFF << (8 * lane)
                new = (new & ~lane_mask) | (value & lane_mask)
            if addr != BAUD_DIV and offset != 0:   # byte-0-only registers
                new = old
            model[addr] = new & masks[addr]
        elif kind < 0.85:                          # read an RW register
            addr = random.choice(list(model))
            val = await env.read_ok(addr)
            assert val == model[addr], f"0x{addr:02x}: 0x{val:x} != model 0x{model[addr]:x}"
        elif kind < 0.88:                          # read the write-only TXDATA
            assert await env.read_ok(TXDATA) == 0
        elif kind < 0.93:                          # write a read-only register
            addr = random.choice([RXDATA, STATUS])
            assert await env.write(addr, random.getrandbits(32)) == AxiResp.SLVERR
            cov.sample_event("ro_write_slverr")
        else:                                      # unmapped address
            addr = random.choice(range(0x20, 0x100, 4))
            if random.random() < 0.5:
                assert await env.write(addr, 0xDEAD) == AxiResp.SLVERR
            else:
                val, resp = await env.read(addr)
                assert resp == AxiResp.SLVERR and val == 0


@cocotb.test()
async def test_tx_random(dut):
    """Random bytes at several baud rates arrive intact on the TX pin."""
    env = await setup(dut)
    for div in (2, 4, 9, 23, 70):                  # 2 exercises the clamp to 4
        await env.set_baud(div)
        sent = [rand_byte() for _ in range(40)]
        for b in sent:
            while (await env.read_ok(STATUS)) & 0x1:     # TX_FULL: wait
                await ClockCycles(dut.clk, env.div * 4)
            await env.write_ok(TXDATA, b)
            cov.sample_tx_byte(b)
        for exp in sent:
            got = await env.mon.rx.get()
            assert got == exp, f"div={div}: TX sent 0x{got:02x}, expected 0x{exp:02x}"
        await env.wait_tx_idle()
    assert env.mon.errors == 0


@cocotb.test()
async def test_rx_random(dut):
    """Bytes driven onto RX are read back in order, including a full FIFO."""
    env = await setup(dut)
    for div in (5, 16, 64):
        await env.set_baud(div)
        burst = [rand_byte() for _ in range(DEPTH)]   # exactly fills the FIFO
        for b in burst:
            await env.drv.send(b)
        await ClockCycles(dut.clk, env.div)
        got = []
        while True:
            lvl = await env.rx_level()
            cov.sample_rx_level(lvl, DEPTH)
            val = await env.read_ok(RXDATA)
            if val & 0x8000_0000:
                break
            got.append(val & 0xFF)
            cov.sample_rx_byte(val & 0xFF)
        assert got == burst, f"div={div}: RX mismatch {got} != {burst}"


@cocotb.test()
async def test_loopback_stress(dut):
    """Internal loopback with concurrent producer/consumer and AXI stalls."""
    env = await setup(dut)
    await env.set_baud(6)
    await env.write_ok(CTRL, 0x7)                  # TX_EN | RX_EN | LOOPBACK
    env.random_pauses(0.4)
    data = [rand_byte() for _ in range(200)]
    received = []

    async def consumer():
        while len(received) < len(data):
            val = await env.read_ok(RXDATA)
            if not val & 0x8000_0000:
                received.append(val & 0xFF)

    cons = cocotb.start_soon(consumer())
    for b in data:
        while await env.write(TXDATA, b) == AxiResp.SLVERR:   # FIFO full: retry
            cov.sample_event("tx_full_slverr")
            await ClockCycles(dut.clk, 20)
    await cons
    assert received == data
    assert dut.uart_txd.value == 1, "external TX must stay idle in loopback"


@cocotb.test()
async def test_tx_fifo_full(dut):
    """Writing a full TX FIFO returns SLVERR and loses nothing already queued."""
    env = await setup(dut)
    await env.set_baud(4)
    await env.write_ok(CTRL, 0x2)                  # TX disabled: FIFO fills
    payload = [random.randint(0, 255) for _ in range(DEPTH)]
    for b in payload:
        await env.write_ok(TXDATA, b)
    assert (await env.read_ok(STATUS)) & 0x1, "TX_FULL should be set"
    assert await env.write(TXDATA, 0xAA) == AxiResp.SLVERR
    cov.sample_event("tx_full_slverr")
    await env.write_ok(CTRL, 0x3)                  # enable TX
    for exp in payload:
        assert await env.mon.rx.get() == exp


@cocotb.test()
async def test_interrupts(dut):
    """Each interrupt source asserts irq when enabled; sticky bits clear by W1C."""
    env = await setup(dut)
    await env.set_baud(8)

    # TX_DONE (level): asserted while the transmitter is idle
    await env.write_ok(IRQ_EN, 0x1)
    await ClockCycles(dut.clk, 2)
    assert dut.irq.value == 1
    cov.sample_event("irq_tx_done")
    await env.write_ok(IRQ_EN, 0x0)

    # RX_THRESH (level): fires at 3 bytes, clears when drained below
    await env.write_ok(RX_THRESH, 3)
    await env.write_ok(IRQ_EN, 0x2)
    for b in (0x11, 0x22):
        await env.drv.send(b)
    await ClockCycles(dut.clk, 4)
    assert dut.irq.value == 0
    await env.drv.send(0x33)
    await ClockCycles(dut.clk, 4)
    assert dut.irq.value == 1
    cov.sample_event("irq_rx_thresh")
    await env.read_ok(RXDATA)
    await ClockCycles(dut.clk, 2)
    assert dut.irq.value == 0
    await env.write_ok(CTRL, 0x13)                 # flush RX FIFO
    cov.sample_event("fifo_clear")
    assert await env.rx_level() == 0

    # RX_OVERRUN (sticky): 17 bytes into a 16-deep FIFO
    await env.write_ok(IRQ_EN, 0x4)
    for i in range(DEPTH + 1):
        await env.drv.send(i)
    await ClockCycles(dut.clk, 4)
    assert (await env.read_ok(IRQ_STATUS)) & 0x4
    assert dut.irq.value == 1
    cov.sample_event("rx_overrun")
    cov.sample_event("irq_overrun")
    first = await env.read_ok(RXDATA)
    assert first == 0, "oldest byte must be preserved on overrun"
    await env.write_ok(IRQ_STATUS, 0x4)            # W1C
    await ClockCycles(dut.clk, 2)
    assert not (await env.read_ok(IRQ_STATUS)) & 0x4
    assert dut.irq.value == 0
    cov.sample_event("w1c_clear")
    await env.write_ok(CTRL, 0x13)

    # FRAME_ERR (sticky): stop bit driven low, byte must be dropped
    await env.write_ok(IRQ_EN, 0x8)
    await env.drv.send(0x5A, stop_bit=0)
    await ClockCycles(dut.clk, 4)
    assert (await env.read_ok(IRQ_STATUS)) & 0x8
    assert dut.irq.value == 1
    assert await env.rx_level() == 0, "byte with framing error must be dropped"
    cov.sample_event("frame_err")
    cov.sample_event("irq_frame_err")
    await env.write_ok(IRQ_STATUS, 0x8)
    await ClockCycles(dut.clk, 2)
    assert dut.irq.value == 0

    # False start: a 1-cycle glitch must not produce a byte or an error
    await env.drv.glitch(1)
    assert await env.rx_level() == 0
    assert not (await env.read_ok(IRQ_STATUS)) & 0xC
    cov.sample_event("false_start_rejected")


@cocotb.test()
async def test_zz_coverage_report(dut):
    """Prints the functional coverage report and requires 100%."""
    pct = cov.report(dut._log)
    dut._log.info(f"TOTAL FUNCTIONAL COVERAGE: {pct:.1f}%")
    assert pct >= 100.0, f"functional coverage {pct:.1f}% < 100%"
