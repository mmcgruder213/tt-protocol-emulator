# Verification

This document describes how `tt_um_mmcgruder_protocol_emulator`
(Tiny Tapeout IHP 130 nm CMOS5L, 8x4 tiles, 50 MHz clock) is verified,
what the tests check, and what has actually been run.

> **Status:** 9/9 cocotb RTL tests pass locally (2026-12-16,
> Icarus Verilog 12.0, cocotb 2.1.0), and the Tiny Tapeout GDS
> hardening, precheck, and gate-level simulation passed in
> GitHub Actions on 2026-12-13 (see Results). The 2026-12-16
> additions -- the SPI target example, two property-style tests,
> and this write-up -- are software/docs/test only: no RTL,
> `info.yaml`, or workflow change, so the 2026-12-13 hardening
> results apply to exactly the same RTL. The new tests have been
> run locally only; they have not yet run in CI.

## Strategy

Verification is done with cocotb testbenches driving the design at
its pins, the same way a host and a protocol peer would:

1. **Load through the real host interface.** Tests assemble each
   example program with `tools/assembler.py` and load the resulting
   16-bit words through the SPI mode 0 host interface (command
   `0x01`, MSB first, `LOAD_SCK` slower than `clk / 8`). No test
   back-doors the instruction memory, so the load path -- command
   decode, byte assembly, auto-increment addressing -- is exercised
   by every test.
2. **Start and observe at the pins.** Tests pulse `START`, then check
   behaviour on the protocol pins `P0`-`P7` (`uio[7:0]`, modelled in
   `test/tb.v` as a bus with pull-ups that either the DUT or the
   testbench can drive) and the status outputs `RUNNING`, `DONE`,
   `FLAG`, and `PC[3:0]`.
3. **Model the other end of the bus.** Each protocol test models its
   peer in Python: a UART receiver/transmitter, an SPI target for
   the controller example, an SPI controller for the target example,
   and an I2C target (ACK and NACK variants). Peers decode at the
   waveform level -- bit values, ordering, framing, and timing --
   rather than trusting the DUT's own status reporting.
4. **Read results back through the host interface.** Tests use
   command `0x02` to read the status byte, data register, and PC,
   verifying received bytes and status codes exactly as host
   software would.
5. **Check properties, not only examples.** Two tests assert
   relations that must hold for any program/data, not one fixed
   vector: a delay-swap property (changing one `WAIT` operand by
   N cycles must shift the resulting waveform edge by exactly N
   cycles, with everything else unchanged) and seeded randomized
   full-duplex loopback against a reference model. These are
   described below.

Testing through the load interface and the pins -- rather than
probing internal state -- is deliberate: it verifies the contract
the host and the external hardware actually see, and it catches
integration bugs (pin mapping, direction/open-drain control,
start/stop handling) that unit tests of the sequencer alone would
miss. The one internal signal a test does inspect is `uio_oe`, to
prove the SPI target tristates MISO while deselected; on the
pull-up bus model a tristated pin and a driven-high pin read the
same, so the output-enable is the only way to check that contract.

## Tests

All nine tests live in `test/test.py` and run with `make` in
`test/` (Icarus Verilog). Instruction counts are the assembled
sizes of the example programs (64-word limit).

| Test | Program | What is checked |
|---|---|---|
| `test_uart_tx` | `uart_tx.asm` (21 instr) | Capture `P0`, decode 115200 baud 8N1: bytes must be `"Hi\n"`, idle-high, start/stop bits per frame, mid-bit sampling at 434 cycles/bit |
| `test_uart_rx` | `uart_rx.asm` (9 instr) | Modelled UART transmitter drives `P1` with `0x5A` at 115200 baud; after `DONE`, data register read via command `0x02` must be `0x5A` and the status DONE bit set |
| `test_spi_controller` | `spi_controller.asm` (22 instr) | Modelled mode 0 target: CS framing, MOSI bytes `0xA5`, `0x3C` MSB first, ~1 MHz SCK; data register must hold last received byte `0xC3` (target sent `0x5A`, `0xC3`) |
| `test_i2c_controller_ack` | `i2c_controller.asm` (51 instr) | Modelled I2C target on open-drain SDA/SCL with pull-ups: exactly one START and one STOP, bytes `[0xA0, 0x3C]` (address `0x50` write, data), data register `0x01` (ACK success) |
| `test_i2c_controller_nack` | `i2c_controller.asm` | Same target never ACKs: only `[0xA0]` is sent, STOP still issued, data register `0xEE` (NACK) |
| `test_ws2812` | `ws2812.asm` (38 instr) | Decode 72 pulse-width bits on `P0`: GRB bytes for red/green/blue pixels, `0`/`1` highs inside datasheet windows, bit period, >50 us reset/latch lows before and after. Measured: highs 17 cycles (0.34 us) / 35 cycles (0.70 us), period 62-66 cycles (1.24 us intra-byte) |
| `test_spi_target` | `spi_target.asm` (20 instr) | Modelled mode 0 controller at 1 MHz SCK (50-cycle period) sends `0x3D`, `0xA6` in one CS assertion: MISO must return `0xC5`, `0x96` MSB first, data register must hold `0xA6`, and MISO must be tristated (`uio_oe` low) before CS assertion and after release/`HALT`, driven in between |
| `test_spi_target_randomized` | `spi_target.asm` with substituted TX constants | 8 seeded-random transfers (seed 20261216), 16 bytes: reference model predicts MISO bytes and final data register for random target/controller byte pairs; all must match |
| `test_delay_swap_property` | Synthetic 8-instruction pulse program | Two programs differing only in one `WAIT` operand (200 vs 337): rising edge must shift by exactly 137 cycles and pulse width must be identical. Measured: rise at sample 207 -> 344 (shift 137), width 101 cycles in both |

## Property-style tests

**Delay-swap.** Protocol tests check timing against tolerance
windows (baud rates, WS2812 datasheet limits), which would not
catch a systematic off-by-a-few-cycles error in `WAIT`. The
delay-swap test checks the underlying property directly: timing
is instruction-counted and deterministic, so increasing one
`WAIT` operand by 137 must move every later edge by exactly 137
cycles and change nothing else. It assembles both programs from
source, loads each through the host interface, captures `P0`
every cycle, and asserts the exact shift and equal pulse widths.
Measured on 2026-12-16: shift exactly 137 cycles, width 101
cycles in both runs (the unchanged `WAIT 100` plus the `CLR`
instruction).

**Randomized loopback.** The fixed-vector SPI target test proves
one byte pair; the randomized test proves the shift-register
behaviour against a reference model over data the test author did
not pick. It takes the actual `spi_target.asm` source, substitutes
only its `TX0`/`TX1` `.equ` constants with seeded-random bytes,
and for each of 8 transfers also sends seeded-random controller
bytes. The model is trivial and independent of the RTL: MISO must
carry the target's two bytes MSB first, and the data register
must end with the controller's second byte. All 16 bytes matched
on 2026-12-16. The fixed seed makes any future failure
reproducible; widening the seed set or byte count is cheap if
more coverage is wanted.

## Coverage

### Host interface

Exercised by every test: program load with command `0x01`
(auto-incrementing addresses from 0, MSB first), `START` rising
edge beginning execution at address 0, `RUNNING`/`DONE` status,
and -- in the UART RX, SPI, and I2C tests -- status/data/PC
readback with command `0x02`.

Implemented in RTL but **not** directly tested: loading being
ignored while running, the `STOP` pin (halt, PC to 0, pins to
inputs), address wrap when loading more than 64 words, and
unknown-command handling. These are documented behaviour, not
verified behaviour, and are listed here so the distinction is
explicit.

### ISA / sequencer

The six examples plus the synthetic delay-swap program exercise:
`OUT`, `DIR`, `OD` (including open-drain release so the I2C
target can pull SDA low for ACK, and `DIR` toggling to tristate
MISO in the SPI target), `WAIT` (baud/clock/pulse timing, plus
exact cycle counting in the delay-swap test), `WAITPIN` (UART
start-bit sync, I2C clock-stretch honouring, SPI target CS/SCK
synchronisation), `LOAD`, `SHL`/`SHR` with flag capture,
`SHIN`/`SHINR` in both bit orders, `SETCNT`/`DJNZ` loops,
`JFLAG` (I2C ACK branch, WS2812 bit-value branch), `CALL`/`RET`
byte subroutines, PINOP set/clear/pin<-flag/pin<-shift[7], and
`HALT` setting `DONE`.

Not exercised by any current test: `NOP`, `JMP`, and `JNFLAG`
(no example needs them), maximum `WAIT` counts, counter wrap
(`SETCNT 0` / `DJNZ` underflow), and nested `CALL` (link-register
overwrite -- a documented design limitation, not a feature).
Coverage is therefore example- and property-driven, not
exhaustive over operand corner cases.

## Bug found by testing: startup glitch

The first test run caught a real bug class worth recording. The
example programs originally set pin direction (`DIR`) before the
idle output value (`OUT`), so for one instruction the pin drove
whatever stale value was in the output register -- a glitch on
UART TX / I2C SDA at startup, which a real receiver could read as
a start bit or a START condition. The fix is program order, not
RTL: every example now sets `OUT` (idle value), then `OD`, then
`DIR` (enable drivers last). The SPI target follows the same
rule in its stronger form: `OUT`/`OD` first, `DIR 0` (MISO
tristated), and MISO is only enabled after `OUTMSB` has presented
the correct first bit. This is exactly the kind of bug pin-level
tests exist to catch; a sequencer unit test would have passed
throughout.

## Known limits

Design limits (documented, not bugs):

- **One protocol at a time.** A single sequencer runs one program;
  concurrent protocols would need more engines. Switching
  protocols means stopping, loading a new program, and starting
  again.
- **1-deep call stack.** One link register; a `CALL` inside a
  subroutine overwrites the return address. Programs are
  structured as a main sequence plus one helper level.
- **`WAITPIN` has no timeout.** If the awaited level never comes
  (no UART start bit, an SPI controller that stops clocking
  mid-byte or never releases CS, a stretched I2C clock that never
  releases), the program waits until the host pulses `STOP`.
  Recovery is a host responsibility.
- **Program memory is not reset.** Contents after reset are
  undefined/stale; the host must load before `START`, including
  after reset. Tests always follow this sequence.
- **64 words, one 8-bit data register, no data memory.**
  Multi-byte state beyond one byte lives in immediates, the
  counter/flag, or host-side re-runs (e.g. the SPI target leaves
  only the last received byte for readback).
- **Externally clocked rate limit.** Target-role programs poll
  pins through a 2-flop synchroniser, so the external clock's
  half period must cover edge observation plus 1-2 instructions.
  The SPI target is verified at 1 MHz SCK; no faster rate is
  claimed.

Verification limits: RTL-level cocotb simulation plus the
Tiny Tapeout gate-level simulation in CI. No formal verification,
no exhaustive operand-corner coverage (see above), and no
hardware-in-the-loop testing -- the chip has not been fabricated,
so electrical behaviour, real pull-ups, and level shifting are
untested. Timing claims are cycle counts at the nominal 50 MHz
clock, not measured silicon timing.

## How to run

```sh
cd test
make            # RTL simulation, Icarus Verilog + cocotb
```

Each test loads its program through the host SPI interface as
described above; no manual waveform inspection is required for a
pass/fail result, though `tb.fst` is dumped for debugging.
Requirements are pinned in `test/requirements.txt`
(cocotb 2.1.0).

## Results

| Item | Result | Notes |
|---|---|---|
| cocotb RTL tests (2026-12-16, local) | **9 passed, 0 failed** | `make` in `test/`, Icarus Verilog 12.0, cocotb 2.1.0. The six 2026-12-13 tests plus: SPI target exchange MOSI `0x3D`/`0xA6` vs MISO `0xC5`/`0x96` at 1 MHz SCK with MISO tristate checks, randomized SPI target loopback (8 transfers / 16 bytes, seed 20261216), delay-swap property (WAIT 200->337 shifted the edge by exactly 137 cycles, width unchanged at 101 cycles). Local only; not yet run in CI. No RTL change. |
| cocotb RTL tests (2026-12-13, local) | **6 passed, 0 failed** | `make` in `test/`, Icarus Verilog 12.0, cocotb 2.1.0. Tests: UART TX decode of "Hi\n", UART RX of 0x5A, SPI exchange A5/3C vs 5A/C3, I2C write [0xA0, 0x3C] with ACK (status 0x01), I2C NACK (status 0xEE), WS2812 GRB decode of red/green/blue pixels with measured highs 0.34 us (`0`) / 0.70 us (`1`) and 1.24 us bit period. (The original five tests also passed with cocotb 1.9.2 via `make MODULE=test`.) |
| Generic synthesis sanity | **2,972 cells** | Yosys 0.44 `synth` (technology-independent cells; 1,024 flip-flops are the program memory). Not PDK-mapped, no timing claim. Unchanged: RTL identical since 2026-12-13. |
| Tiny Tapeout precheck | **passed** | GitHub Actions gds workflow run 2026-12-13: https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445155 (precheck job success). |
| Synthesis / GDS (LibreLane) | **passed** | Same run: gds job success (IHP CMOS5L, 8x4 tiles, 50 MHz). |
| Gate-level simulation | **passed** | Same run: gl_test job success. Note this exercised the 2026-12-13 test suite against the hardened netlist; the 2026-12-16 tests have run at RTL only. |
| CI test workflow | **passed** | https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445162 (2026-12-13 suite) |
| CI docs workflow | **passed** | https://github.com/mmcgruder213/tt-protocol-emulator/actions/runs/49191445211 |

Note: the gds workflow's overall conclusion is "failure" solely
because the optional `viewer` job (3D layout viewer page) failed;
the gds, precheck, and gl_test jobs in that run all succeeded.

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
GDS hardening, and gate-level simulation runs recorded below),
and anything not yet run is labelled as such. In particular, the
2026-12-16 additions (SPI target example, property and randomized
tests, and this write-up) changed no RTL, and their test results
below are from local runs only until they are pushed and CI
re-runs them.
