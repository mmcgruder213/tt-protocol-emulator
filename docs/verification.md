# Verification

This document describes how `tt_um_mmcgruder_protocol_emulator`
(Tiny Tapeout IHP 130 nm CMOS5L, 8×4 tiles, 50 MHz clock) is verified,
what the tests cover, and where results will be recorded.

> **Status:** cocotb RTL tests pass locally, and the Tiny Tapeout
> GDS hardening, precheck, and gate-level simulation passed in
> GitHub Actions on 2026-12-13 (see Results).

## Approach

Verification is done with cocotb testbenches driving the design at its
pins, the same way a host and a protocol target would:

1. **Load through the real host interface.** Tests assemble each
   example program with `tools/assembler.py` and load the resulting
   16-bit words through the SPI mode 0 host interface (command `0x01`,
   MSB first, `LOAD_SCK` slower than `clk / 8`). No test back-doors
   the instruction memory, so the load path — command decode, byte
   assembly, auto-increment addressing — is exercised by every test.
2. **Start and observe at the pins.** Tests pulse `START`, then check
   behaviour on the protocol pins `P0`–`P7` (`uio[7:0]`) and the status
   outputs `RUNNING`, `DONE`, `FLAG`, and `PC[3:0]`.
3. **Model the other end of the bus.** Where a protocol needs a peer,
   the testbench models it: a UART receiver/transmitter for the UART
   examples, an SPI target for the SPI controller example, and an I2C
   target for the I2C controller example. Waveform-level checks
   (bit values, ordering, and timing within tolerance) complement the
   peer models.
4. **Read results back through the host interface.** Tests use command
   `0x02` to read the status byte, data register, and PC, verifying
   received bytes and status codes exactly as host software would.

Testing through the load interface and the pins — rather than probing
internal state — is deliberate: it verifies the contract the host and
the external hardware actually see, and it catches integration bugs
(pin mapping, direction/open-drain control, start/stop handling) that
unit tests of the sequencer alone would miss.

## Test coverage

### Host interface

- Program load with command `0x01`: instruction words land at
  auto-incrementing addresses starting at 0, MSB first.
- Status read with command `0x02`: returns
  `{RUNNING, DONE, 6'b0}`, then the data register, then the PC, over
  three dummy bytes.
- Loading is rejected/ignored while the engine is running.
- `START` rising edge begins execution at address 0; `RUNNING` asserts
  during execution and `DONE` asserts after `HALT`.
- `STOP` rising edge halts execution, returns PC to 0, and returns the
  protocol pins to inputs.

### Example programs (end-to-end)

Each example is loaded through the host interface and checked at the
pins:

- **UART TX** (`examples/uart_tx.asm`): capture the waveform on `P0`
  and decode it as 115200 baud 8N1; the decoded bytes must be
  `"Hi\n"`, with idle-high line, start bit, 8 data bits LSB first, and
  stop bit per frame, and bit timing consistent with 115200 baud at
  the 50 MHz clock.
- **UART RX** (`examples/uart_rx.asm`): drive `P1` with a modelled
  115200 baud 8N1 transmitter sending a known byte; after `DONE`, read
  the data register via command `0x02` and check it equals the byte
  sent.
- **SPI controller** (`examples/spi_controller.asm`): modelled SPI
  mode 0 target on `SCK=P0`, `MOSI=P1`, `MISO=P2`, `CS=P3`; check CS
  framing, clock idle level and edge alignment (mode 0), ~1 MHz clock
  rate, and that MOSI carries `0xA5` followed by `0x3C`, MSB first.
- **I2C controller** (`examples/i2c_controller.asm`): modelled I2C
  target with `SDA=P0`, `SCL=P1` as open-drain lines with pull-ups;
  check start condition, address `0x50` with write bit, data byte
  `0x3C`, ~100 kHz clock, and stop condition. Two cases:
  - **ACK case:** target acknowledges address and data; data register
    read back via command `0x02` must be `0x01`.
  - **NACK case:** target does not acknowledge; data register must be
    `0xEE`.
- **WS2812 LED driver** (`examples/ws2812.asm`): capture the
  single-wire waveform on `P0`, decode bits by pulse width, and
  check the three 24-bit GRB pixels (red, green, blue) plus timing:
  `0` highs and `1` highs inside the WS2812 datasheet windows
  (~0.35 µs / ~0.70 µs ± 0.15 µs), bit period ~1.25 µs, and
  reset/latch lows longer than 50 µs before and after the frame.

### ISA / sequencer behaviour

The example programs collectively exercise the instruction set, and
the tests check the observable effects of:

- Pin control: `OUT`, `DIR`, `OD` (including open-drain release so the
  modelled I2C target can pull SDA low for ACK), and `PINOP`
  set/clear/pin←flag/pin←shift[7].
- Timing: `WAIT` cycle counts (via measured baud/clock periods) and
  `WAITPIN` synchronisation (UART start-bit detection).
- Data movement: `LOAD`, `SHL`/`SHR` with flag capture of the shifted-
  out bit, `SHIN`/`SHINR` sampling in both bit orders.
- Control flow: `JMP`, `JFLAG`/`JNFLAG` (I2C ACK branch), `SETCNT`/
  `DJNZ` bit loops, `CALL`/`RET` (SPI byte subroutine), `NOP`, and
  `HALT` setting `DONE`.

### Known limitations of the current verification

- Coverage is example-driven: instruction combinations and operand
  corner cases not used by the five examples (for example maximum
  `WAIT` counts, counter wrap behaviour, or address wrap when loading
  more than 64 words) are not yet covered by dedicated tests.
- The call stack is one level deep by design; nested `CALL` behaviour
  (link register overwrite) is a documented limitation, not a tested
  feature.
- Tests are RTL-level cocotb simulations. Gate-level simulation,
  timing closure, and Tiny Tapeout precheck results are separate steps
  whose outcomes will be recorded below once run; nothing about them
  is claimed in advance.
- Instruction memory contents after reset are undefined by design
  (not cleared by reset); tests always load a program before `START`,
  matching the required host sequence.

## How to run

The cocotb tests live with the project testbench and are run through
the project's standard Tiny Tapeout test flow (RTL simulation). Each
test loads its example program through the host SPI interface as
described above; no manual waveform inspection is required for a
pass/fail result, though waveforms can be dumped for debugging.

## Results

Local runs on 2026-12-13 (pre-publication working tree):

| Item | Result | Notes |
|---|---|---|
| cocotb RTL tests | **6 passed, 0 failed** | `make` in `test/`, Icarus Verilog 12.0, cocotb 2.1.0. Tests: UART TX decode of "Hi\\n", UART RX of 0x5A, SPI exchange A5/3C vs 5A/C3, I2C write [0xA0, 0x3C] with ACK (status 0x01), I2C NACK (status 0xEE), WS2812 GRB decode of red/green/blue pixels with measured highs 0.34 µs (`0`) / 0.70 µs (`1`) and 1.24 µs bit period. (The original five tests also passed with cocotb 1.9.2 via `make MODULE=test`.) |
| Generic synthesis sanity | **2,972 cells** | Yosys 0.44 `synth` (technology-independent cells; 1,024 flip-flops are the program memory). Not PDK-mapped, no timing claim. |
| Tiny Tapeout precheck | **passed** | GitHub Actions gds workflow run 2026-12-13: https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445155 (precheck job success). |
| Synthesis / GDS (LibreLane) | **passed** | Same run: gds job success (IHP CMOS5L, 8x4 tiles, 50 MHz). |
| Gate-level simulation | **passed** | Same run: gl_test job success. |
| CI test workflow | **passed** | https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445162 |
| CI docs workflow | **passed** | https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445211 |

Note: the gds workflow's overall conclusion is "failure" solely because
the optional `viewer` job (3D layout viewer page) failed; the gds,
precheck, and gl_test jobs in that run all succeeded.

The first test run caught a real bug class worth recording: example
programs originally set pin direction before the idle output value,
producing a glitch on TX/SDA at startup. Examples now set OUT, then
OD, then DIR.

## AI assistance disclosure

The RTL, assembler, example programs, tests, and documentation for this
project were developed with AI assistance. Human review is pending
before submission. In particular, the verification approach above and
any results recorded in this document should be checked by a human
against the actual test output before the design is submitted.
