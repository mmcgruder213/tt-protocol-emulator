; UART receiver, 115200 baud 8N1 at 50 MHz clock.
; RX on protocol pin P1 (input, idle high).
; Waits for one byte, then halts with the byte in the shift/data
; register, readable over the host interface (command 0x02).
;
; Bit period = 434 cycles. After detecting the start-bit falling
; edge, wait 1.5 bit times to sample bit 0 in the middle, then
; sample every 434 cycles (SHINR + WAIT 432 + DJNZ = 434).

.equ RX 1

        DIR   0                 ; all pins inputs
        OD    0
        WAITPIN RX, 0           ; wait for start bit
        WAIT  650               ; ~1.5 bit times to mid-bit-0
        SETCNT 8
bit_loop:
        SHINR RX                ; sample bit into MSB, shift right
        WAIT  432
        DJNZ  bit_loop
        HALT                    ; byte is in the data register
