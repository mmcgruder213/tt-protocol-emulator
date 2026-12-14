; WS2812 (NeoPixel) LED driver on P0 (DIN), push-pull.
; Sends three pixels -- red, green, blue -- as 24-bit GRB values,
; MSB first, then holds the line low for the >50 us reset/latch.
;
; This is the timing-critical case for the sequencer: WS2812 bits
; are encoded by pulse width on a single wire, with no clock line
; to hide behind. At the 50 MHz clock (20 ns/cycle) the datasheet
; targets are:
;   '0' bit: high ~0.35 us (17-18 cycles), period ~1.25 us
;   '1' bit: high ~0.70 us (35 cycles),    period ~1.25 us
;   reset:   low  > 50 us  (>2500 cycles)
; Tolerances are roughly +/-0.15 us on each pulse, so counting
; instructions works, but every cycle in the bit loop matters.
;
; Bit-loop cycle accounting (every instruction is 1 cycle except
; WAIT, which takes its operand):
;   SHL          flag <- next data bit (MSB first)
;   SET DIN      rising edge
;   JFLAG one    branch on the bit value
;   -- '0' path: WAIT 15, CLR  -> high = 1 (JFLAG) + 15 + 1 = 17
;      cycles = 0.34 us. Then WAIT 42, DJNZ, SHL, SET -> low =
;      42 + 3 = 45 cycles = 0.90 us. Period 62 cycles = 1.24 us.
;   -- '1' path: WAIT 33, CLR  -> high = 1 + 33 + 1 = 35 cycles
;      = 0.70 us. Then WAIT 24, DJNZ, SHL, SET -> low = 24 + 3
;      = 27 cycles = 0.54 us. Period 62 cycles = 1.24 us.
; Both paths take the same total cycles, so the bit period is
; constant regardless of the data -- only the duty cycle changes,
; which is exactly how WS2812 encoding works.
;
; Between bytes there is a small extra low gap (RET, LOAD, CALL,
; SETCNT, SHL = 5 cycles) before the next rising edge; WS2812
; parts tolerate this as long as it stays well under the reset
; time, and 5 cycles (0.1 us) is far below it.

.equ DIN 0

        OUT   0                 ; idle low (before DIR, no glitch)
        OD    0                 ; push-pull
        DIR   0b00000001        ; DIN is an output
        WAIT  3000              ; 60 us low: reset/latch, clean start
        ; Pixel 1: red   (GRB = 00 FF 00)
        LOAD  0x00
        CALL  ws_byte
        LOAD  0xFF
        CALL  ws_byte
        LOAD  0x00
        CALL  ws_byte
        ; Pixel 2: green (GRB = FF 00 00)
        LOAD  0xFF
        CALL  ws_byte
        LOAD  0x00
        CALL  ws_byte
        LOAD  0x00
        CALL  ws_byte
        ; Pixel 3: blue  (GRB = 00 00 FF)
        LOAD  0x00
        CALL  ws_byte
        LOAD  0x00
        CALL  ws_byte
        LOAD  0xFF
        CALL  ws_byte
        WAIT  3000              ; 60 us low: latch the new colours
        HALT

; Send the byte in the shift register, MSB first, as WS2812 bits.
ws_byte:
        SETCNT 8
bit_loop:
        SHL                     ; flag <- next bit
        SET   DIN               ; rising edge starts the bit
        JFLAG one_bit
        WAIT  15                ; '0': high total 17 cycles
        CLR   DIN
        WAIT  42                ; '0': low total 45 cycles
        DJNZ  bit_loop
        RET
one_bit:
        WAIT  33                ; '1': high total 35 cycles
        CLR   DIN
        WAIT  24                ; '1': low total 27 cycles
        DJNZ  bit_loop
        RET
