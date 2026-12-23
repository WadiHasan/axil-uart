"""Cycle-based UART bus functional models (driver + monitor), 8N1."""
import cocotb
from cocotb.queue import Queue
from cocotb.triggers import ClockCycles, RisingEdge


class UartDriver:
    """Drives bytes into the DUT's uart_rxd pin."""

    def __init__(self, pin, clk):
        self.pin = pin
        self.clk = clk
        self.div = 16
        self.pin.value = 1

    async def send(self, byte, stop_bit=1):
        self.pin.value = 0                                   # start bit
        await ClockCycles(self.clk, self.div)
        for i in range(8):                                   # data, LSB first
            self.pin.value = (byte >> i) & 1
            await ClockCycles(self.clk, self.div)
        self.pin.value = stop_bit                            # stop bit
        await ClockCycles(self.clk, self.div)
        if stop_bit == 0:                                    # recover the line
            self.pin.value = 1
            await ClockCycles(self.clk, self.div * 2)

    async def glitch(self, cycles=1):
        """Short low pulse that must NOT be accepted as a start bit."""
        self.pin.value = 0
        await ClockCycles(self.clk, cycles)
        self.pin.value = 1
        await ClockCycles(self.clk, self.div * 2)


class UartMonitor:
    """Decodes frames on the DUT's uart_txd pin into a queue of bytes."""

    def __init__(self, pin, clk, log):
        self.pin = pin
        self.clk = clk
        self.log = log
        self.div = 16
        self.rx = Queue()
        self.errors = 0
        cocotb.start_soon(self._run())

    async def _run(self):
        while True:
            await RisingEdge(self.clk)
            if self.pin.value != 0:
                continue
            div = self.div
            await ClockCycles(self.clk, div // 2)            # centre of start bit
            if self.pin.value != 0:
                self.log.error("UART monitor: start bit not held")
                self.errors += 1
                continue
            byte = 0
            for i in range(8):
                await ClockCycles(self.clk, div)
                byte |= int(self.pin.value) << i
            await ClockCycles(self.clk, div)
            if self.pin.value != 1:
                self.log.error("UART monitor: framing error on TX line")
                self.errors += 1
            await self.rx.put(byte)
