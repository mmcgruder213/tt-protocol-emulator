"""Cocotb tests for the programmable protocol emulator.

Each test loads an example program through the host SPI interface,
starts the sequencer, and verifies the protocol pins against a
software model of the other end of the link.
"""

import os
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
from assembler import assemble  # noqa: E402

EXAMPLES = os.path.join(os.path.dirname(__file__), "..", "examples")
CLK_PERIOD_NS = 20  # 50 MHz


def make_clock(dut):
    try:
        return Clock(dut.clk, CLK_PERIOD_NS, unit="ns")  # cocotb >= 2.0
    except TypeError:
        return Clock(dut.clk, CLK_PERIOD_NS, units="ns")  # cocotb 1.9
UART_BIT_CYCLES = 434  # 50 MHz / 115200


class Host:
    """Bit-banged host load interface on ui_in[2:0], MISO on uo_out[2]."""

    def __init__(self, dut):
        self.dut = dut
        self.ui = 0b00000100  # CS_N idle high

    def _apply(self):
        self.dut.ui_in.value = self.ui

    async def cycles(self, n):
        for _ in range(n):
            await RisingEdge(self.dut.clk)

    async def spi_byte(self, byte):
        received = 0
        for bit in range(7, -1, -1):
            self.ui = (self.ui & ~0b011) | (((byte >> bit) & 1) << 1)
            self._apply()
            await self.cycles(4)
            self.ui |= 0b001  # SCK high
            self._apply()
            await self.cycles(2)
            received = (received << 1) | ((int(self.dut.uo_out.value) >> 2) & 1)
            await self.cycles(2)
            self.ui &= ~0b001  # SCK low
            self._apply()
            await self.cycles(4)
        return received

    async def spi_transfer(self, data):
        self.ui &= ~0b100  # CS_N low
        self._apply()
        await self.cycles(8)
        received = []
        for byte in data:
            received.append(await self.spi_byte(byte))
        self.ui |= 0b100  # CS_N high
        self._apply()
        await self.cycles(8)
        return received

    async def load_program(self, asm_name):
        with open(os.path.join(EXAMPLES, asm_name)) as f:
            words = assemble(f.read())
        payload = [0x01]
        for word in words:
            payload += [word >> 8, word & 0xFF]
        await self.spi_transfer(payload)
        return len(words)

    async def start(self):
        self.ui |= 0b01000
        self._apply()
        await self.cycles(10)
        self.ui &= ~0b01000
        self._apply()

    async def read_status(self):
        received = await self.spi_transfer([0x02, 0x00, 0x00, 0x00])
        return received[1], received[2], received[3]  # status, data, pc

    async def wait_done(self, timeout_cycles=200_000):
        for _ in range(timeout_cycles // 50):
            if (int(self.dut.uo_out.value) >> 1) & 1:
                return
            await self.cycles(50)
        raise AssertionError("sequencer did not halt (DONE never set)")


async def reset(dut):
    dut.ena.value = 1
    dut.ui_in.value = 0b00000100
    dut.ext_out.value = 0
    dut.ext_oe.value = 0
    dut.rst_n.value = 0
    for _ in range(10):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    for _ in range(10):
        await RisingEdge(dut.clk)


def pin(dut, index):
    return (int(dut.uio_bus.value) >> index) & 1


@cocotb.test()
async def test_uart_tx(dut):
    """uart_tx.asm sends "Hi\\n" at 115200 baud on P0."""
    cocotb.start_soon(make_clock(dut).start())
    await reset(dut)
    host = Host(dut)
    await host.load_program("uart_tx.asm")

    samples = []
    capturing = True

    async def capture():
        while capturing:
            await RisingEdge(dut.clk)
            samples.append(pin(dut, 0))

    cocotb.start_soon(capture())
    await host.start()
    await host.wait_done()
    capturing = False
    await host.cycles(10)

    # Decode 8N1 frames from the sampled waveform.
    decoded = []
    i = 1
    while i < len(samples):
        if samples[i - 1] == 1 and samples[i] == 0:  # start-bit edge
            byte = 0
            for bit in range(8):
                sample_at = i + int(UART_BIT_CYCLES * (bit + 1.5))
                assert sample_at < len(samples), "truncated UART frame"
                byte |= samples[sample_at] << bit
            stop_at = i + int(UART_BIT_CYCLES * 9.5)
            assert samples[stop_at] == 1, "missing UART stop bit"
            decoded.append(byte)
            i = stop_at
        else:
            i += 1
    assert decoded == [0x48, 0x69, 0x0A], f"decoded {decoded}, expected 'Hi\\n'"
    dut._log.info(f"UART TX decoded: {bytes(decoded)!r}")


@cocotb.test()
async def test_uart_rx(dut):
    """uart_rx.asm receives one 115200 baud byte on P1."""
    cocotb.start_soon(make_clock(dut).start())
    await reset(dut)
    host = Host(dut)
    await host.load_program("uart_rx.asm")
    await host.start()
    await host.cycles(100)

    # Drive a UART frame (0x5A) into P1.
    dut.ext_oe.value = 0b00000010
    frame = [0] + [(0x5A >> bit) & 1 for bit in range(8)] + [1]
    for level in frame:
        dut.ext_out.value = level << 1
        await host.cycles(UART_BIT_CYCLES)
    dut.ext_oe.value = 0

    await host.wait_done()
    status, data, _pc = await host.read_status()
    assert status & 0x40, f"DONE bit not set in status {status:#04x}"
    assert data == 0x5A, f"received {data:#04x}, expected 0x5a"
    dut._log.info(f"UART RX received: {data:#04x}")


@cocotb.test()
async def test_spi_controller(dut):
    """spi_controller.asm exchanges two bytes, mode 0, with a target."""
    cocotb.start_soon(make_clock(dut).start())
    await reset(dut)
    host = Host(dut)
    await host.load_program("spi_controller.asm")

    tx_bytes = [0x5A, 0xC3]  # target -> controller
    rx_bytes = []            # controller -> target
    state = {"byte_idx": 0, "bit_idx": 7, "current": 0, "prev_sck": 0, "prev_cs": 1}

    async def spi_target():
        dut.ext_oe.value = 0b00000100  # drive MISO (P2)
        dut.ext_out.value = ((tx_bytes[0] >> 7) & 1) << 2
        while True:
            await RisingEdge(dut.clk)
            sck, mosi, cs = pin(dut, 0), pin(dut, 1), pin(dut, 3)
            if state["prev_cs"] == 1 and cs == 0:
                state.update(byte_idx=0, bit_idx=7, current=0)
                dut.ext_out.value = ((tx_bytes[0] >> 7) & 1) << 2
            if cs == 0 and state["prev_sck"] == 0 and sck == 1:
                state["current"] = (state["current"] << 1) | mosi
            if cs == 0 and state["prev_sck"] == 1 and sck == 0:
                if state["bit_idx"] == 0:
                    rx_bytes.append(state["current"])
                    state["current"] = 0
                    state["byte_idx"] += 1
                    state["bit_idx"] = 7
                else:
                    state["bit_idx"] -= 1
                if state["byte_idx"] < len(tx_bytes):
                    bit = (tx_bytes[state["byte_idx"]] >> state["bit_idx"]) & 1
                    dut.ext_out.value = bit << 2
            state["prev_sck"], state["prev_cs"] = sck, cs

    cocotb.start_soon(spi_target())
    await host.start()
    await host.wait_done()
    await host.cycles(100)

    assert rx_bytes == [0xA5, 0x3C], f"target received {rx_bytes}"
    _status, data, _pc = await host.read_status()
    assert data == 0xC3, f"controller received {data:#04x}, expected 0xc3"
    dut._log.info(f"SPI exchanged MOSI={rx_bytes} MISO last={data:#04x}")


class I2CTarget:
    """Minimal I2C target model: records bytes, optionally ACKs."""

    def __init__(self, dut, ack=True):
        self.dut = dut
        self.ack = ack
        self.bytes = []
        self.starts = 0
        self.stops = 0

    async def run(self):
        dut = self.dut
        prev_sda, prev_scl = 1, 1
        in_transfer = False
        bit_count = 0
        current = 0
        driving_ack = False
        while True:
            await RisingEdge(dut.clk)
            sda, scl = pin(dut, 0), pin(dut, 1)
            if prev_sda == 1 and sda == 0 and scl == 1:
                self.starts += 1
                in_transfer = True
                bit_count = 0
                current = 0
            elif prev_sda == 0 and sda == 1 and scl == 1:
                self.stops += 1
                in_transfer = False
            elif in_transfer and prev_scl == 0 and scl == 1:
                bit_count += 1
                if bit_count <= 8:
                    current = (current << 1) | sda
                    if bit_count == 8:
                        self.bytes.append(current)
                        current = 0
            elif in_transfer and prev_scl == 1 and scl == 0:
                if bit_count == 8 and self.ack and not driving_ack:
                    dut.ext_oe.value = 0b00000001  # pull SDA low for ACK
                    dut.ext_out.value = 0
                    driving_ack = True
                elif bit_count == 9:
                    dut.ext_oe.value = 0
                    driving_ack = False
                    bit_count = 0
            prev_sda, prev_scl = sda, scl


@cocotb.test()
async def test_i2c_controller_ack(dut):
    """i2c_controller.asm writes 0x3C to address 0x50 with ACKs."""
    cocotb.start_soon(make_clock(dut).start())
    await reset(dut)
    host = Host(dut)
    await host.load_program("i2c_controller.asm")

    target = I2CTarget(dut, ack=True)
    cocotb.start_soon(target.run())
    await host.start()
    await host.wait_done()
    await host.cycles(100)

    assert target.starts == 1 and target.stops == 1, \
        f"starts={target.starts} stops={target.stops}"
    assert target.bytes == [0xA0, 0x3C], f"target received {target.bytes}"
    _status, data, _pc = await host.read_status()
    assert data == 0x01, f"status data {data:#04x}, expected 0x01 (success)"
    dut._log.info(f"I2C wrote {target.bytes} with ACK, status {data:#04x}")


@cocotb.test()
async def test_i2c_controller_nack(dut):
    """Without ACK, i2c_controller.asm reports NACK status 0xEE."""
    cocotb.start_soon(make_clock(dut).start())
    await reset(dut)
    host = Host(dut)
    await host.load_program("i2c_controller.asm")

    target = I2CTarget(dut, ack=False)
    cocotb.start_soon(target.run())
    await host.start()
    await host.wait_done()
    await host.cycles(100)

    assert target.bytes == [0xA0], f"target received {target.bytes}"
    assert target.stops == 1, f"stops={target.stops}"
    _status, data, _pc = await host.read_status()
    assert data == 0xEE, f"status data {data:#04x}, expected 0xee (NACK)"
    dut._log.info(f"I2C NACK handled, status {data:#04x}")
