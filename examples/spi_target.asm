; SPI target (peripheral), mode 0 (CPOL=0, CPHA=0).
; SCK=P0, MOSI=P1, MISO=P2, CS=P3 (CS active low) -- the same pin
; assignment as spi_controller.asm, with the roles reversed: here
; an external controller supplies SCK and CS, and this program is
; clocked by it. That is the point of the example: the sequencer
; is not only a controller that generates timing with WAIT, it can
; also be a target that synchronises to somebody else's clock
; with WAITPIN.
;
; Behaviour: wait for CS to assert, exchange two bytes full
; duplex (transmit TX0 then TX1 on MISO, MSB first, while
; receiving two bytes on MOSI), wait for CS to release, then
; halt with the second received byte in the shift/data register,
; readable over the host interface (command 0x02). MISO is
; tristated while CS is high, as a real SPI target on a shared
; bus must be; it is only driven between CS assertion and
; release. One CS assertion is handled per run; pulse START
; again (after reloading if desired) for the next transfer.
;
; Why this fits the ISA so well: SPI full duplex is exactly what
; the single shift register does. OUTMSB presents the current
; MSB on MISO; SHIN MOSI then shifts the register left and
; brings the received bit in at the LSB, which simultaneously
; brings the next transmit bit to the MSB. No second register
; or data memory is needed. WAITPIN on SCK replaces all timing
; generation: sample MOSI after the rising edge (mode 0), then
; present the next MISO bit after the falling edge.
;
; Rate limit: there are no WAITs, so the maximum SCK rate is set
; by the polling loop, not by a timing constant. Each SCK half
; period must leave room for WAITPIN to observe the edge through
; the 2-flop pin synchroniser plus the 1-2 instructions that
; follow it (SHIN after rising; OUTMSB + DJNZ after falling).
; The cocotb test verifies this program against a modelled
; controller clocking SCK at 1 MHz (50-cycle period at 50 MHz).
; Faster clocks are not claimed: as SCK approaches the polling
; latency, edges would be missed, and WAITPIN has no timeout,
; so a controller that stops clocking mid-byte (or never
; releases CS) leaves the program waiting until STOP is pulsed.

.equ SCK  0
.equ MOSI 1
.equ MISO 2
.equ CS   3
.equ TX0  0xC5
.equ TX1  0x96

        OUT   0                 ; MISO value defined before DIR
        OD    0                 ; push-pull
        DIR   0                 ; all inputs: MISO tristated
        WAITPIN CS, 0           ; wait for chip select
        LOAD  TX0
        CALL  spi_byte
        LOAD  TX1
        CALL  spi_byte
        WAITPIN CS, 1           ; wait for CS release
        DIR   0                 ; tristate MISO again
        HALT                    ; 2nd received byte in data reg

; Exchange the byte in the shift register, MSB first, clocked
; by the external controller. On return the shift register
; holds the received byte.
spi_byte:
        OUTMSB MISO             ; present MSB before 1st rising edge
        DIR   0b00000100        ; drive MISO only while selected
        SETCNT 8
bit_loop:
        WAITPIN SCK, 1          ; rising edge: MOSI valid
        SHIN  MOSI              ; sample MOSI, shift TX left
        WAITPIN SCK, 0          ; falling edge
        OUTMSB MISO             ; present next MISO bit
        DJNZ  bit_loop
        RET
