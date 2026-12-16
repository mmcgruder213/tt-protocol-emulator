<!---
This file is used to generate your project datasheet. Please fill in the
information below and delete any unused sections.

You can also include images in this folder and reference them in the
markdown. Each image must be less than 512 KB in size, and the combined
size of all images must be less than 1 MB.
-->

## How it works

This chip is a programmable protocol emulator: a small sequencer that
runs a program loaded by the host, rather than fixed UART, SPI, and I2C
hardware blocks. The same silicon can emulate different serial
protocols — with different timings, bit ordering, and pin assignments —
by loading a different program, and it can be reprogrammed after
fabrication.

The design (`tt_um_mmcgruder_protocol_emulator`, Tiny Tapeout IHP
130 nm CMOS5L, 8×4 tiles, 50 MHz clock) contains:

- A single sequencer executing one instruction at a time
- A 64 × 16-bit instruction memory implemented in flip-flops
- An 8-bit shift / data register for transmitting and receiving bytes
- An 8-bit loop counter for bit and byte loops
- A 1-bit flag, used for shifted-out bits, sampled pin values, and
  conditional jumps
- A 1-deep call link register for one level of subroutine call
- 8 bidirectional protocol pins, `P0`–`P7` on `uio[7:0]`, each with
  programmable direction and open-drain mask

Most instructions execute in one clock cycle (20 ns at 50 MHz).
`WAIT imm12` pauses for `imm12` cycles to generate protocol timing such
as baud-rate bit periods, and `WAITPIN` waits for a pin to reach a
given level, which is how a program synchronises to an incoming start
bit or a clock edge. Single-pin set/clear operations, shifts that move
bits between the data register, the flag, and the pins, and
counter-based loops provide the primitives from which UART, SPI, I2C,
and similar bit-serial protocols are built in software.

The host interface is an SPI mode 0 slave on the dedicated inputs:
`ui_in[0]` is `LOAD_SCK`, `ui_in[1]` is `LOAD_MOSI`, `ui_in[2]` is
`LOAD_CS_N` (active low), and `uo_out[2]` is `LOAD_MISO`. The load
clock must run slower than `clk / 8`. Two commands are supported:

- `0x01` — write program. The following bytes are 16-bit instruction
  words, most-significant byte first, written from address 0 with
  auto-increment, wrapping at 64 words.
- `0x02` — read status. The host clocks three dummy bytes and receives
  a status byte `{RUNNING, DONE, 6'b0}`, then the shift / data
  register, then the program counter.

Loading is only accepted while the engine is not running. A rising edge
on `START` (`ui_in[3]`) begins execution at address 0; a rising edge on
`STOP` (`ui_in[4]`) halts execution, returns the program counter to 0,
and returns the protocol pins to inputs. `uo_out[0]` is `RUNNING`,
`uo_out[1]` is `DONE` (set by the `HALT` instruction), `uo_out[3]` is
the flag, and `uo_out[7:4]` shows `PC[3:0]`. `ui_in[7:5]` are reserved.

The instruction memory is not cleared by reset, so a program must be
loaded before `START` is pulsed, including after reset.

Example programs are included: a 115200 baud 8N1 UART transmitter on
`P0` sending `"Hi\n"`, a 115200 baud UART receiver on `P1` that leaves
the received byte in the data register for host readback, an SPI mode 0
controller at ~1 MHz (`SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3`) sending
`0xA5` and `0x3C`, and an I2C controller at ~100 kHz (`SDA=P0`,
`SCL=P1`, open-drain) that writes `0x3C` to address `0x50`, checks for
ACK, and leaves `0x01` for success or `0xEE` for NACK in the data
register, a WS2812 (NeoPixel) LED driver on `P0` that sends red,
green, and blue 24-bit GRB pixels with cycle-counted pulse-width
timing (0.34 µs / 0.70 µs highs, 1.24 µs period, 60 µs reset/latch),
and an SPI mode 0 target (`SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3`)
that is clocked by an external controller, exchanges two bytes full
duplex inside one chip-select assertion, tristates MISO while
deselected, and leaves the second received byte in the data
register. The target example demonstrates the sequencer in a
peripheral role, synchronising to an external clock with `WAITPIN`
instead of generating timing itself.
An assembler (`tools/assembler.py`, with labels, `.equ`
constants, expressions, and `;` comments) turns example or user
programs into instruction words for loading.

## How to test

You need a host that can act as an SPI mode 0 master (for example a
microcontroller or a Tiny Tapeout demo board with suitable firmware)
connected to `LOAD_SCK`, `LOAD_MOSI`, `LOAD_CS_N`, and `LOAD_MISO`,
plus control of `START` and `STOP`. Keep `LOAD_SCK` below `clk / 8`
(below 6.25 MHz with the 50 MHz clock).

1. Reset the chip and make sure the engine is stopped (`RUNNING` on
   `uo_out[0]` low; pulse `STOP` if unsure). The protocol pins are
   inputs in this state.
2. Assemble an example program with `tools/assembler.py`, or use a
   pre-assembled word list.
3. Load the program: pull `LOAD_CS_N` low, send command byte `0x01`,
   then send each 16-bit instruction word most-significant byte first,
   then release `LOAD_CS_N`.
4. Connect the protocol pins for the example you loaded (see External
   hardware), then pulse `START` high and back low.
5. Observe `RUNNING` (`uo_out[0]`) while the program executes and
   `DONE` (`uo_out[1]`) when it halts. `FLAG` (`uo_out[3]`) and
   `PC[3:0]` (`uo_out[7:4]`) are available for debugging.
6. To read results, send command `0x02` and clock three dummy bytes:
   you receive the status byte, the data register, and the PC. For the
   UART receive example the data register holds the received byte; for
   the I2C example it holds `0x01` on ACK success or `0xEE` on NACK.
7. Pulse `STOP` at any time to halt, reset the PC to 0, and return the
   protocol pins to inputs. Load a different program and repeat to
   switch protocols without changing hardware.

Suggested checks per example:

- **UART TX** (`examples/uart_tx.asm`): connect `P0` to a UART receiver
  or logic analyser set to 115200 baud, 8N1. After `START` you should
  receive `Hi` followed by a newline, then `DONE` should go high.
- **UART RX** (`examples/uart_rx.asm`): drive `P1` from a 115200 baud
  8N1 UART transmitter and send one byte after `START`. When `DONE`
  goes high, read the data register with command `0x02`; it should
  contain the byte you sent.
- **SPI controller** (`examples/spi_controller.asm`): connect `P0`
  (SCK), `P1` (MOSI), `P2` (MISO), and `P3` (CS) to an SPI mode 0
  target or logic analyser. After `START` you should see CS assert and
  the bytes `0xA5` then `0x3C` clocked out on MOSI at ~1 MHz.
- **I2C controller** (`examples/i2c_controller.asm`): connect `P0`
  (SDA) and `P1` (SCL) to an I2C target at address `0x50` with pull-ups
  on both lines. After `START` the chip writes `0x3C` to that address
  at ~100 kHz; the data register then reads `0x01` if the target
  ACKed, or `0xEE` if it NACKed (for example with no target connected).
- **WS2812 LED driver** (`examples/ws2812.asm`): connect `P0` to the
  DIN pin of a WS2812/NeoPixel strip (with a common ground; level
  shifting may be needed for 5 V strips). After `START` the first
  three pixels should light red, green, and blue.
- **SPI target** (`examples/spi_target.asm`): connect `P0` (SCK),
  `P1` (MOSI), `P2` (MISO), and `P3` (CS) to an SPI mode 0
  controller. Pulse `START`, then assert CS and clock two bytes:
  MISO returns `0xC5` then `0x96`, and after CS is released the
  data register (command `0x02`) holds the second byte the
  controller sent. Verified in simulation at 1 MHz SCK; the
  program has no timing constants of its own, so the usable SCK
  rate is limited by its `WAITPIN` polling loop.

## External hardware

- A host with an SPI mode 0 master interface (microcontroller, single-
  board computer, or demo-board firmware) for loading programs and
  reading status, plus two digital outputs (or switches/buttons) for
  `START` and `STOP`.
- Whatever the loaded program talks to, connected to the protocol pins
  `P0`–`P7` (`uio[7:0]`): for example a UART receiver/transmitter, an
  SPI target or controller, or an I2C target, or a logic analyser /
  oscilloscope to observe the waveforms directly.
- Pull-up resistors on any open-drain pins. In particular the I2C
  example requires pull-ups on `SDA` (`P0`) and `SCL` (`P1`), since
  open-drain outputs only pull low. Use values appropriate for your bus
  capacitance and the ~100 kHz clock (a few kΩ is typical).
- No other external components are required; the protocol pins are
  3.3 V Tiny Tapeout I/O, so level shifting may be needed for targets
  at other voltages.
