# Architecture

This document describes the architecture of
`tt_um_mmcgruder_protocol_emulator`, a programmable protocol emulator
for Tiny Tapeout (IHP 130 nm CMOS5L, 8×4 tiles, 50 MHz clock), by
Michael McGruder.

The central design decision is to implement **one programmable
sequencer** rather than fixed UART, SPI, and I2C blocks. Protocol
behaviour — timing, bit ordering, framing, pin assignment, and error
handling — is defined by a program the host loads after fabrication.
The same silicon can therefore be retargeted to a different protocol,
a different baud rate, or a corrected timing without a respin, at the
cost of a 64-word program-size limit and cycle-counted (rather than
hardware-timed) protocol edges.

## Block overview

```text
                         ui_in[0] LOAD_SCK
                         ui_in[1] LOAD_MOSI
                         ui_in[2] LOAD_CS_N
                         ui_in[3] START
                         ui_in[4] STOP
                              │
                              ▼
                    ┌───────────────────┐      uo_out[2] LOAD_MISO
   host ──SPI──────▶│  Host load /      │──────────────────────▶ host
                    │  status interface │
                    └─────────┬─────────┘
                              │ write words / read status,
                              │ data register, PC
                              ▼
                    ┌───────────────────┐
                    │ Instruction       │
                    │ memory 64 × 16    │   (flip-flops)
                    └─────────┬─────────┘
                              │ instruction word
                              ▼
   ┌────────────────────────────────────────────────┐
   │ Sequencer                                      │
   │   PC (6 bit)        link register (1 deep)     │
   │   shift/data reg    loop counter (8 bit)       │
   │   flag              wait counter               │
   │   pin output reg    direction reg   OD mask    │
   └──────────────────────┬─────────────────────────┘
                          │
                          ▼
                    uio[7:0]  P0..P7   (bidirectional protocol pins)

   Status out: uo_out[0] RUNNING, uo_out[1] DONE,
               uo_out[3] FLAG, uo_out[7:4] PC[3:0]
```

## Sequencer state

| State element | Width | Purpose |
|---|---|---|
| Program counter (PC) | 6 bits | Address of the current instruction (0–63) |
| Instruction memory | 64 × 16 bits | Loaded program; flip-flop based |
| Shift / data register | 8 bits | Byte being transmitted, received, or returned to the host |
| Loop counter | 8 bits | Bit/byte loop counts for `DJNZ` |
| Flag | 1 bit | Shifted-out bit, sampled pin value, conditional-jump condition |
| Link register | 6 bits, 1 deep | Return address for `CALL` / `RET` |
| Pin output register | 8 bits | Value driven on output protocol pins |
| Pin direction register | 8 bits | Per-pin direction (1 = output) |
| Open-drain mask | 8 bits | Per-pin open-drain select |
| Wait counter | 12 bits | Remaining cycles for `WAIT` |

There is no data memory and no register file. Programs keep working
values in the shift/data register, the counter, the flag, the pin
output register, and immediates embedded in instructions. This keeps
the datapath small and makes timing fully deterministic: with the
exception of `WAIT` and `WAITPIN`, every instruction completes in
exactly one clock cycle, so protocol timing is computed by counting
instructions and `WAIT` cycles at the known 50 MHz clock (20 ns per
cycle).

## Execution model

- Execution starts at address 0 on a rising edge of `START`
  (`ui_in[3]`). `RUNNING` (`uo_out[0]`) is high while executing.
- Each cycle, the instruction at PC is decoded and executed, and PC
  advances to the next address unless the instruction redirects it
  (`JMP`, `JFLAG`, `JNFLAG`, `DJNZ`, `CALL`, `RET`) or stalls it
  (`WAIT`, `WAITPIN`).
- `HALT` stops execution and sets `DONE` (`uo_out[1]`).
- A rising edge on `STOP` (`ui_in[4]`) halts execution immediately,
  sets PC to 0, and returns all protocol pins to inputs. This gives the
  host a clean way to recover the bus and load a new program.
- Subroutines are one level deep: `CALL` stores the return address in
  the single link register and `RET` jumps back to it. A `CALL` inside
  a subroutine overwrites the link register, so programs must structure
  shared code (for example a single "send byte" routine) to avoid
  nesting. In practice one level is enough for the target protocols:
  a main sequence that calls a bit- or byte-level helper.
- The instruction memory is not cleared by reset. Its contents after
  reset must be treated as undefined/stale, and the host must load a
  program before pulsing `START`.

## Instruction set architecture

Instructions are 16 bits: opcode in `[15:12]`, operand fields in
`[11:0]`.

| Opcode | Mnemonic | Encoding / operand | Semantics |
|---|---|---|---|
| `0x0` | `NOP` | `imm = 0` | No operation |
| `0x0` | `RET` | `imm = 1` | PC ← link register |
| `0x0` | `CALL addr6` | `imm[11:10] = 2'b10`, `addr6` in low bits | Link ← PC+1; PC ← `addr6` |
| `0x1` | `OUT imm8` | `imm8` | Pin output register ← `imm8` |
| `0x2` | `DIR imm8` | `imm8` | Direction register ← `imm8` |
| `0x3` | `OD imm8` | `imm8` | Open-drain mask ← `imm8` |
| `0x4` | `WAIT imm12` | `imm12` | Stall for `imm12` cycles |
| `0x5` | `WAITPIN pin, level` | `pin[11:9]`, `level[8]` | Stall until protocol pin `pin` = `level` |
| `0x6` | `JMP addr6` | `addr6` | PC ← `addr6` |
| `0x7` | `JFLAG addr6` | `addr6` | If flag = 1, PC ← `addr6` |
| `0x8` | `JNFLAG addr6` | `addr6` | If flag = 0, PC ← `addr6` |
| `0x9` | `LOAD imm8` | `imm8` | Shift/data register ← `imm8` |
| `0xA` | `SHL` | — | Data reg ← data reg << 1; flag ← old bit 7 |
| `0xA` | `SHR` | `imm` bit 0 = 1 | Data reg ← data reg >> 1; flag ← old bit 0 |
| `0xB` | `SHIN pin` | `pin` | Data reg ← (data reg << 1) \| pin; flag ← pin |
| `0xB` | `SHINR pin` | `pin`, `imm` bit 3 = 1 | Data reg ← (data reg >> 1) \| (pin << 7); flag ← pin |
| `0xC` | `SETCNT imm8` | `imm8` | Loop counter ← `imm8` |
| `0xD` | `DJNZ addr6` | `addr6` | Counter ← counter − 1; if counter ≠ 0, PC ← `addr6` |
| `0xE` | `PINOP` | `op[11:10]`, `pin[2:0]` | Single-pin operation (below) |
| `0xF` | `HALT` | — | Stop; `DONE` ← 1 |

`PINOP` sub-operations:

| `op[11:10]` | Semantics |
|---|---|
| `00` | Set pin: output register bit `pin` ← 1 |
| `01` | Clear pin: output register bit `pin` ← 0 |
| `10` | Output register bit `pin` ← flag |
| `11` | Output register bit `pin` ← shift register bit 7 |

### Why these instructions

The ISA is shaped by what bit-serial protocols need, and nothing more:

- **Pin control** — `OUT` sets all eight pins at once (useful for
  initialisation and parallel values); `PINOP` toggles one pin without
  disturbing the others (clock edges, start/stop bits); `DIR` and `OD`
  configure direction and open-drain behaviour per pin, which is what
  lets the same pins be push-pull SPI signals in one program and
  open-drain I2C signals in another.
- **Timing** — `WAIT imm12` gives cycle-accurate delays up to 4095
  cycles (~81.9 µs at 50 MHz) in one instruction, covering baud-rate
  bit periods and bus clock half-periods. `WAITPIN` synchronises to
  external events: a UART start bit, an SPI clock from another
  controller, or I2C clock stretching.
- **Data movement** — `LOAD`, `SHL`/`SHR`, and `SHIN`/`SHINR` move
  bits between the data register, the flag, and the pins in either bit
  order. MSB-first protocols (SPI, I2C) use `SHL` + `PINOP pin=flag`
  (or `pin=shift[7]`) to transmit and `SHIN` to receive; LSB-first
  protocols (UART) use `SHR` to transmit and `SHINR` to receive.
- **Control flow** — `JMP`, flag-conditional jumps, `SETCNT`/`DJNZ`
  counted loops, and one level of `CALL`/`RET` cover bit loops, byte
  loops, ACK checks (`SHIN` sets the flag, `JFLAG`/`JNFLAG` branches on
  it), and shared send/receive subroutines.
- **Host-visible result** — whatever a program leaves in the data
  register can be read back by the host, so received bytes and status
  codes need no extra result register.

## Protocol pins

`uio[7:0]` are protocol pins `P0`–`P7` (`uio[0]` = `P0`, …, `uio[7]` =
`P7`). For each pin, the direction register selects input or output,
and the open-drain mask selects push-pull or open-drain drive:

- Push-pull output: the pin is driven to the output-register value.
- Open-drain output: the pin is pulled low when the output-register
  bit is 0 and released (high-impedance) when it is 1; an external
  pull-up provides the high level. This is required for I2C-style
  wired-AND buses and allows a target to pull the line low for ACK or
  clock stretching while the program samples it with `SHIN`/`WAITPIN`.
- Input: the pin value can be sampled by `SHIN`/`SHINR` and waited on
  with `WAITPIN`.

`STOP` returns all protocol pins to inputs, so a halted or stopped
program never holds a bus.

## Host load and status interface

The host interface is an SPI mode 0 slave using `LOAD_SCK`
(`ui_in[0]`), `LOAD_MOSI` (`ui_in[1]`), `LOAD_CS_N` (`ui_in[2]`,
active low), and `LOAD_MISO` (`uo_out[2]`). `LOAD_SCK` must be slower
than `clk / 8` (below 6.25 MHz at 50 MHz) so the slave logic, clocked
by the system clock, can synchronise and sample the SPI signals
reliably.

The first byte of a transaction (after `LOAD_CS_N` falls) is a command:

### `0x01` — write program

Subsequent bytes form 16-bit instruction words, most-significant byte
first. Words are written starting at address 0; the write address
auto-increments after each word and wraps from 63 to 0, so loading
more than 64 words overwrites from the start. Loading is only accepted
while the engine is not running, which guarantees the sequencer never
fetches a half-updated program.

### `0x02` — read status

The host clocks three dummy bytes and receives, in order:

1. Status byte `{RUNNING, DONE, 6'b0}`
2. Shift / data register
3. Program counter

This single readback path serves polling (`RUNNING`/`DONE`), result
retrieval (data register), and debug (PC, complemented by `FLAG` on
`uo_out[3]` and `PC[3:0]` on `uo_out[7:4]`).

### Start / stop

`START` (`ui_in[3]`) and `STOP` (`ui_in[4]`) are rising-edge triggered,
so the host pulses them rather than holding levels. `START` begins
execution at address 0. `STOP` halts, zeroes the PC, and tristates the
protocol pins (all inputs). `ui_in[7:5]` are reserved.

## Timing model

- Clock: 50 MHz, 20 ns per cycle.
- All instructions except `WAIT` and `WAITPIN` take exactly 1 cycle.
- `WAIT imm12` takes `imm12` cycles.
- `WAITPIN` takes as many cycles as the external signal requires; the
  program resumes once the pin matches the requested level.

Because timing is deterministic and counted in cycles, protocol rates
are set by choosing `WAIT` values in the program:

- **UART 115200 baud:** bit period ≈ 8.68 µs ≈ 434 cycles at 50 MHz.
  The transmit example drives each bit with `PINOP`/`OUT` plus a
  `WAIT` making up the remainder of the bit period; the receive
  example uses `WAITPIN` to catch the start-bit falling edge, waits
  half a bit to reach mid-bit, then samples with `SHINR` once per bit
  period.
- **SPI ~1 MHz:** clock period 1 µs = 50 cycles, split into low and
  high half-periods with `WAIT`s around the `SCK` pin operations.
- **I2C ~100 kHz:** clock period 10 µs = 500 cycles, with `SDA`/`SCL`
  manipulated as open-drain pins and the ACK bit sampled into the flag.
- **SPI target (externally clocked):** no `WAIT` timing at all --
  `WAITPIN` synchronises to the controller's SCK edges, `SHIN`
  samples MOSI after the rising edge, and `OUTMSB` presents the
  next MISO bit after the falling edge. The single shift register
  is the full-duplex shift register: received bits enter at the
  LSB while transmit bits leave from the MSB. The rate limit is
  the polling loop (edge observation through the 2-flop pin
  synchroniser plus 1-2 instructions per edge), not a timing
  constant; verified at 1 MHz SCK (50-cycle period) in simulation,
  with no faster rate claimed.
- **WS2812 ~800 kbit/s:** bits are pulse-width encoded on one wire
  with no clock, so the bit loop branches on the shifted-out bit
  (`SHL` + `JFLAG`) to choose the high time: 17 cycles (0.34 µs) for
  a `0`, 35 cycles (0.70 µs) for a `1`, with both paths totalling
  62 cycles (1.24 µs) per bit. This is the tightest timing in the
  example set — a few cycles of loop overhead would push pulses out
  of the WS2812 tolerance window — and it is verified by measuring
  the simulated waveform.

Faster or slower variants of the same protocols only need different
`WAIT` constants, which the assembler's expressions and `.equ`
constants make easy to parameterise.

## Example programs as architecture checks

The six examples exercise disjoint corners of the ISA, which is the
point of the programmable approach:

| Example | Pins | Key ISA features used |
|---|---|---|
| `examples/uart_tx.asm` | TX = `P0` | `LOAD`, `SHR` + flag to pin, `SETCNT`/`DJNZ` bit loop, `WAIT` baud timing; sends `"Hi\n"` at 115200 8N1 |
| `examples/uart_rx.asm` | RX = `P1` | `WAITPIN` start-bit sync, half-bit `WAIT`, `SHINR` LSB-first sampling; byte left in data register for host read |
| `examples/spi_controller.asm` | `SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3` | `SHL` MSB-first transmit, `SHIN` receive, `CALL`/`RET` byte subroutine, `WAIT` ~1 MHz clock; sends `0xA5`, `0x3C` |
| `examples/i2c_controller.asm` | `SDA=P0`, `SCL=P1` (open-drain) | `OD` mask, start/stop conditions via `PINOP`, ACK sampling into flag with conditional branch; writes `0x3C` to address `0x50` at ~100 kHz, result `0x01` (ACK) / `0xEE` (NACK) in data register |
| `examples/ws2812.asm` | `DIN=P0` | `SHL` + `JFLAG` data-dependent pulse widths, equal-length bit paths, `CALL`/`RET` byte subroutine; sends red/green/blue 24-bit GRB pixels, 0.34 µs / 0.70 µs highs at 1.24 µs period, 60 µs reset/latch |
| `examples/spi_target.asm` | `SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3` (inputs except MISO) | Target role: `WAITPIN` on CS and both SCK edges, `SHIN` + `OUTMSB` full-duplex shifting in the one data register, `DIR` toggling to tristate MISO while deselected; 20 instructions, exchanges `0xC5`/`0x96` for two received bytes, second received byte left for host readback; verified at 1 MHz external SCK |

## Assembler

`tools/assembler.py` assembles source programs into the 16-bit words
loaded with host command `0x01`. It supports labels, `.equ` constants,
expressions in operands, and `;` comments. Keeping timing constants as
named expressions (for example, cycles per bit derived from the clock
and baud rate) makes the examples auditable and retargetable.

## Limitations and trade-offs

- **Program size:** 64 instructions. Sufficient for single-protocol
  controllers with one subroutine level, but not for large state
  machines or multi-byte packet processing with buffering.
- **Call depth:** one link register; no nested calls and no stack.
- **No data memory:** one 8-bit data register, one counter, one flag.
  Multi-byte transfers are unrolled, looped with immediates, or
  streamed by re-running/reloading programs from the host.
- **Cycle-counted timing:** edges are placed by instruction counting,
  so very fast protocols are limited by the 50 MHz clock and the
  minimum instruction granularity; the design targets the
  100 kHz–few-MHz class of serial buses.
- **Host load rate:** `LOAD_SCK < clk / 8`; loading a full 64-word
  program is 129 bytes on the wire, which is negligible at any
  reasonable SPI rate.
- **Instruction memory persistence:** not cleared by reset; the host
  must load before starting. This avoids reset-time clearing logic in
  the flip-flop memory but puts the load-before-start obligation on
  host software.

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
