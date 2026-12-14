; UART transmitter, 115200 baud 8N1 at 50 MHz clock.
; TX on protocol pin P0. Sends "Hi\n" once, then halts.
;
; Bit period = 50 MHz / 115200 = 434 cycles. The bit loop body
; (SHR + OUTFLAG + WAIT + DJNZ) is WAIT+3 cycles, so WAIT = 431.

.equ TX 0
.equ BIT_WAIT 431

        OUT   0b00000001        ; TX idle high
        OD    0                 ; push-pull
        DIR   0b00000001        ; P0 output, rest inputs
        WAIT  434               ; idle for one bit time
        LOAD  0x48              ; 'H'
        CALL  tx_byte
        LOAD  0x69              ; 'i'
        CALL  tx_byte
        LOAD  0x0A              ; '\n'
        CALL  tx_byte
        HALT

; Send the byte in the shift register, LSB first.
tx_byte:
        CLR   TX                ; start bit
        WAIT  433
        SETCNT 8
bit_loop:
        SHR                     ; flag = next data bit
        OUTFLAG TX
        WAIT  BIT_WAIT
        DJNZ  bit_loop
        SET   TX                ; stop bit
        WAIT  434
        RET
