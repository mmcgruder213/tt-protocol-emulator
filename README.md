# Programmable Protocol Emulator

**Top module:** `tt_um_mmcgruder_protocol_emulator`  
**Author:** Michael McGruder  
**Target:** Tiny Tapeout, IHP 130 nm CMOS5L, 8×4 tiles  
**Clock:** 50 MHz  
**Competition:** Jane Street protocol emulator ASIC — deadline January 18, 2027

A small programmable protocol engine for Tiny Tapeout. Instead of fixed
UART, SPI, and I2C blocks, the chip contains a single sequencer that runs
a program loaded by the host after fabrication. The same silicon can
therefore emulate different serial protocols — or variants, timings, and
pin assignments that were not decided before tapeout — by loading a
different program.

UART transmit and receive, an SPI controller, an SPI target, an
I2C controller, and a WS2812 (NeoPixel) LED driver are provided as
example programs, not as dedicated hardware. The SPI target is the
counterpart to the controller examples: clocked by an external
controller and synchronising with `WAITPIN`, it shows the same
sequencer in a target (peripheral) role.

## Design summary

- Single sequencer executing one instruction at a time
- 64 × 16-bit instruction memory, implemented in flip-flops
- 8-bit shift / data register
- 8-bit loop counter
- 1-bit flag
- 1-deep call link register (one level of `CALL` / `RET`)
- 8 bidirectional protocol pins, `P0`–`P7`, each with programmable
  direction and open-drain mask
- Host program loading and status readback over an SPI mode 0 slave
  interface
- Reprogrammable after fabrication: load a new program while the engine
  is stopped, then start it again

Most instructions execute in 1 clock cycle. `WAIT imm12` takes `imm12`
cycles, and `WAITPIN` waits until the selected pin reaches the requested
level. At 50 MHz one cycle is 20 ns.

## Pinout

### Dedicated inputs — `ui_in`

| Pin | Name | Description |
|---|---|---|
| `ui_in[0]` | `LOAD_SCK` | Host load SPI clock |
| `ui_in[1]` | `LOAD_MOSI` | Host load SPI data in |
| `ui_in[2]` | `LOAD_CS_N` | Host load SPI chip select, active low |
| `ui_in[3]` | `START` | Rising edge starts execution at address 0 |
| `ui_in[4]` | `STOP` | Rising edge halts execution, sets PC to 0, and returns protocol pins to inputs |
| `ui_in[7:5]` | — | Reserved |

### Dedicated outputs — `uo_out`

| Pin | Name | Description |
|---|---|---|
| `uo_out[0]` | `RUNNING` | High while a program is executing |
| `uo_out[1]` | `DONE` | Set by `HALT` |
| `uo_out[2]` | `LOAD_MISO` | Host load SPI data out |
| `uo_out[3]` | `FLAG` | Current flag value |
| `uo_out[7:4]` | `PC[3:0]` | Low four bits of the program counter |

### Bidirectional pins — `uio`

| Pin | Name | Description |
|---|---|---|
| `uio[7:0]` | `P0`–`P7` | Protocol pins; direction and open-drain behaviour are set by the program (`DIR` / `OD`) |

`uio[0]` is `P0`, `uio[1]` is `P1`, and so on through `uio[7]` = `P7`.

## Host interface

The host loads programs and reads status through an SPI mode 0 slave
interface on `LOAD_SCK`, `LOAD_MOSI`, `LOAD_CS_N`, and `LOAD_MISO`.

- SPI mode 0 (clock idle low, data sampled on the rising edge)
- `LOAD_SCK` must run slower than `clk / 8` — below 6.25 MHz at a
  50 MHz system clock
- `LOAD_CS_N` is active low
- Loading is only accepted while the engine is not running

### Command `0x01` — write program

The first byte after chip select is the command `0x01`. Every following
byte is part of a 16-bit instruction word, sent most-significant byte
first. Words are written starting at address 0 and the address
auto-increments after each word, wrapping from address 63 back to 0.

```text
CS_N  ‾‾\________________________________________/‾‾
MOSI      [ 0x01 ][ word0 MSB ][ word0 LSB ][ word1 MSB ] ...
```

### Command `0x02` — read status

The first byte is the command `0x02`. The host then clocks three dummy
bytes; `LOAD_MISO` returns, in order:

1. Status byte: `{RUNNING, DONE, 6'b0}`
2. Shift / data register
3. Program counter (PC)

This is how a host retrieves a received byte — for example the byte
captured by the UART receive example — or a status code left in the data
register by a program, such as the I2C example's ACK/NACK result.

### Starting, stopping, and reset

- Pulse `START` (rising edge) to begin execution at address 0.
- Pulse `STOP` (rising edge) to halt immediately: PC returns to 0 and
  the protocol pins return to inputs.
- The instruction memory is **not** cleared by reset. Always load a
  program before pulsing `START`, including after reset, so execution
  never depends on stale or undefined memory contents.

Typical sequence:

1. Hold the engine stopped (`RUNNING` low; pulse `STOP` if unsure).
2. Load a program with command `0x01`.
3. Pulse `START`.
4. Wait for `DONE` (`uo_out[1]`) or poll status with command `0x02`.
5. Read the data register with command `0x02` if the program leaves a
   result there.

## Instruction set

Instructions are 16 bits wide. The opcode is bits `[15:12]`; the
remaining bits hold the immediate, address, or pin fields described
below.

| Opcode | Mnemonic | Operand | Description |
|---|---|---|---|
| `0x0` | `NOP` | `imm = 0` | No operation |
| `0x0` | `RET` | `imm = 1` | Return from subroutine (PC ← link register) |
| `0x0` | `CALL` | `addr6`, `imm[11:10] = 2'b10` | Call subroutine at `addr6`; link register ← return address |
| `0x1` | `OUT` | `imm8` | Pin output register ← `imm8` |
| `0x2` | `DIR` | `imm8` | Pin direction register ← `imm8` (1 = output) |
| `0x3` | `OD` | `imm8` | Open-drain mask ← `imm8` |
| `0x4` | `WAIT` | `imm12` | Wait `imm12` clock cycles |
| `0x5` | `WAITPIN` | `pin[11:9]`, `level[8]` | Wait until protocol pin `pin` equals `level` |
| `0x6` | `JMP` | `addr6` | Jump to `addr6` |
| `0x7` | `JFLAG` | `addr6` | Jump to `addr6` if flag is set |
| `0x8` | `JNFLAG` | `addr6` | Jump to `addr6` if flag is clear |
| `0x9` | `LOAD` | `imm8` | Shift / data register ← `imm8` |
| `0xA` | `SHL` | — | Shift data register left; flag ← old MSB |
| `0xA` | `SHR` | `imm` bit 0 = 1 | Shift data register right; flag ← old LSB |
| `0xB` | `SHIN` | `pin` | Shift data register left, pin value into LSB; flag ← pin |
| `0xB` | `SHINR` | `pin`, `imm` bit 3 = 1 | Shift data register right, pin value into MSB; flag ← pin |
| `0xC` | `SETCNT` | `imm8` | Loop counter ← `imm8` |
| `0xD` | `DJNZ` | `addr6` | Decrement counter; jump to `addr6` if counter is nonzero |
| `0xE` | `PINOP` | `op[11:10]`, `pin[2:0]` | Single-pin operation (see below) |
| `0xF` | `HALT` | — | Stop execution; `DONE` = 1 |

`PINOP` sub-operations, selected by `op[11:10]` with the target pin in
bits `[2:0]`:

| `op[11:10]` | Operation |
|---|---|
| `00` | Set pin (output register bit ← 1) |
| `01` | Clear pin (output register bit ← 0) |
| `10` | Pin ← flag |
| `11` | Pin ← shift register bit 7 |

Notes:

- The call stack is one level deep. A `CALL` inside a subroutine
  overwrites the link register, so nested calls are not supported.
- Addresses are 6 bits, matching the 64-word instruction memory.
- Open-drain pins only pull low; an external pull-up provides the high
  level, as required for buses such as I2C.

See [docs/architecture.md](docs/architecture.md) for the datapath,
execution model, and timing details.

## Assembler

`tools/assembler.py` assembles `.asm` source into 16-bit instruction
words for loading with host command `0x01`. It supports:

- Labels for jump, call, and loop targets
- `.equ` constants
- Expressions in operands
- Comments introduced with `;`

## Example programs

| Example | Behaviour |
|---|---|
| `examples/uart_tx.asm` | 115200 baud 8N1 UART transmit on `P0`; sends `"Hi\n"` |
| `examples/uart_rx.asm` | 115200 baud UART receive on `P1`; received byte is left in the data register for host readback |
| `examples/spi_controller.asm` | SPI mode 0 controller at ~1 MHz; `SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3`; sends `0xA5`, `0x3C` |
| `examples/i2c_controller.asm` | I2C controller at ~100 kHz; `SDA=P0`, `SCL=P1`, both open-drain; writes `0x3C` to address `0x50`, checks ACK, and leaves `0x01` (success) or `0xEE` (NACK) in the data register |
| `examples/ws2812.asm` | WS2812 (NeoPixel) LED driver on `P0`; sends red, green, and blue 24-bit GRB pixels with cycle-counted pulse-width timing (0.34 µs / 0.70 µs highs, 1.24 µs period) and a 60 µs reset/latch |
| `examples/spi_target.asm` | SPI mode 0 target at an externally supplied clock (verified at 1 MHz SCK); `SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3`; exchanges two bytes full duplex inside one CS assertion (transmits `0xC5`, `0x96`), tristates MISO while deselected, and leaves the second received byte in the data register |

These examples demonstrate the intended use of the engine: protocol
timing, bit ordering, and pin assignment live in the loaded program, so
changing baud rate, SPI mode timing, or I2C target address does not
require new silicon.

## Verification

Verification uses cocotb testbenches that load each example program
through the host SPI interface — the same path a real host uses — and
check the resulting pin waveforms, including modelled SPI and I2C
peers (both ACK and NACK cases), a modelled SPI controller driving
the target example, a delay-swap property test (a `WAIT` delta must
shift a waveform edge by exactly that many cycles), and seeded
randomized full-duplex loopback against a reference model. See
[docs/verification.md](docs/verification.md) for the approach and
coverage.

The cocotb suite passes 9/9 tests (Icarus Verilog 12.0, cocotb
2.1.0; the SPI target, property, and randomized tests were added
and run locally on 2026-12-16, with no RTL change) and
a technology-independent Yosys synthesis reports 2,972 cells. On
2026-12-13 the GitHub Actions Tiny Tapeout flow passed end to end:
GDS hardening, precheck, and gate-level simulation all succeeded
(https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445155),
as did the CI test and docs workflows. Details in
docs/verification.md.

## Documentation

- [docs/info.md](docs/info.md) — Tiny Tapeout datasheet (how it works,
  how to test, external hardware)
- [docs/architecture.md](docs/architecture.md) — architecture, ISA
  encoding, and timing model
- [docs/verification.md](docs/verification.md) — verification approach,
  coverage, and results

## AI assistance disclosure

AI assistance was used in developing this project. The RTL,
assembler, example programs, tests, and documentation were drafted
and iterated with an AI assistant, under Michael McGruder's
direction: he set the goals and constraints, chose among the
design options presented, and decided what to build and submit.
He reviewed the resulting repository on 2026-12-13 and approved
it as submission-worthy; additions made after that review are
subject to the same review before submission. Authorship is not
the basis for any claim in these documents -- results are stated
only where they were verified by simulation or CI (cocotb tests
locally and in GitHub Actions, and the Tiny Tapeout precheck,
GDS hardening, and gate-level simulation runs recorded in
docs/verification.md), and anything not yet run is labelled as
such.
