# AXI4-Lite UART Peripheral: RTL + Constrained-Random Verification

![regression](https://github.com/WadiHasan/axil-uart/actions/workflows/ci.yml/badge.svg)

A memory-mapped UART peripheral written in SystemVerilog, sitting behind a
reusable AXI4-Lite slave interface, verified with a Python (cocotb)
constrained-random testbench, SystemVerilog Assertions and functional coverage.

| Result | Value |
|---|---|
| Tests | **8 / 8 passing** |
| Functional coverage | **100%** (59 bins) |
| Code coverage (Verilator line + toggle) | **97%** |
| SystemVerilog Assertions | **14**, active in every test |
| AXI4-Lite transactions per regression | **4,500+**, with random stalls on all 5 channels |
| Bug injection check | Breaking the BVALID handshake is caught by `a_bvalid_hold` |

## Architecture

```mermaid
flowchart LR
    M[AXI4-Lite master] <--> S[axil_slave<br/>AXI to register bus]
    S <--> R[Register file<br/>+ interrupt logic]
    R --> TF[TX FIFO 16x8] --> TX[uart_tx] --> TXD((uart_txd))
    RXD((uart_rxd)) --> RX[uart_rx<br/>sync + mid-bit sample] --> RF[RX FIFO 16x8] --> R
    TX -. loopback .-> RX
    R --> IRQ((irq))
```

`axil_slave` is a generic AXI4-Lite to register-bus bridge (independent AW/W
acceptance, one outstanding read/write, SLVERR on decode errors, read side
effects fire exactly once). It is reused unchanged by the matrix-multiply
accelerator in the next project.

## Register map

| Offset | Name | Access | Description |
|---|---|---|---|
| 0x00 | TXDATA | W | `[7:0]` byte to send. **SLVERR** if the TX FIFO is full |
| 0x04 | RXDATA | R | `[7:0]` received byte (pops FIFO); `[31]` = RX empty |
| 0x08 | STATUS | R | `[0]` TX_FULL `[1]` TX_EMPTY `[2]` RX_FULL `[3]` RX_EMPTY `[4]` TX_BUSY `[12:8]` TX_LEVEL `[20:16]` RX_LEVEL |
| 0x0C | CTRL | RW | `[0]` TX_EN `[1]` RX_EN `[2]` LOOPBACK `[3]` TX_FIFO_CLR `[4]` RX_FIFO_CLR |
| 0x10 | BAUD_DIV | RW | `[15:0]` clock cycles per bit (values below 4 act as 4) |
| 0x14 | IRQ_EN | RW | `[3:0]` interrupt enables |
| 0x18 | IRQ_STATUS | R/W1C | `[0]` TX_DONE `[1]` RX_THRESH `[2]` RX_OVERRUN `[3]` FRAME_ERR |
| 0x1C | RX_THRESH | RW | `[4:0]` RX interrupt threshold |

Writes to read-only registers and accesses to unmapped addresses return **SLVERR**.

## Verification

* **Testbench**: cocotb + `cocotbext-axi` AXI4-Lite master, plus cycle-accurate
  UART driver and monitor (`tb/uart_bfm.py`).
* **Reference model**: Python model of every read/write register, checked on
  300 random accesses with random byte strobes.
* **Stimulus**: random data biased to 0x00/0xFF corners, 8 baud divisors
  (including the clamp), random AXI VALID/READY stalls, concurrent
  producer/consumer traffic in loopback.
* **Assertions** (`rtl/axil_uart_sva.sv`, attached with `bind`): AXI response
  stability, one register access per transaction, legal response codes, FIFO
  invariants, IRQ correctness, idle-high TX line.
* **Coverage** (`tb/coverage.py`): register op x address cross, byte value
  classes, baud ranges, RX FIFO levels, and 13 protocol/error events
  (overrun, framing error, false-start rejection, W1C, FIFO full SLVERR...).

| Test | Checks |
|---|---|
| `test_reset_values` | Documented reset values on every register |
| `test_register_random` | Model-checked random R/W, byte strobes, RO and unmapped SLVERR, AXI stalls |
| `test_tx_random` | 200 random bytes over 5 baud rates decoded on the TX pin |
| `test_rx_random` | RX bursts that exactly fill the FIFO, read back in order |
| `test_loopback_stress` | 200 bytes through internal loopback with 40% AXI stalls |
| `test_tx_fifo_full` | SLVERR on full FIFO without corrupting queued data |
| `test_interrupts` | All 4 IRQ sources, W1C, overrun keeps oldest data, framing error drops byte, glitch rejected |
| `test_zz_coverage_report` | Prints coverage and fails below 100% |

## Running it

**Windows**: run everything inside WSL2 (Ubuntu). One-time setup, in
PowerShell as administrator:

```powershell
wsl --install -d Ubuntu-24.04
```

Reboot, open the Ubuntu app, then:

```bash
sudo apt update
sudo apt install -y build-essential verilator zlib1g-dev gtkwave make git python3-venv
python3 -m venv ~/hw-venv && source ~/hw-venv/bin/activate
pip install -r requirements.txt

cd tb
make                    # full regression, assertions on
make WAVES=1            # also writes dump.fst (open with: gtkwave dump.fst)
make COV=1              # Verilator line/toggle coverage -> coverage.dat
make TESTCASE=test_interrupts
```

Tested with Verilator 5.020 (Ubuntu 24.04 package) and cocotb 1.9.2.

## Repository layout

```
rtl/  axil_slave.sv  sync_fifo.sv  uart_tx.sv  uart_rx.sv  axil_uart.sv  axil_uart_sva.sv
tb/   test_axil_uart.py  uart_bfm.py  coverage.py  Makefile
.github/workflows/ci.yml   # runs the regression on every push
```
