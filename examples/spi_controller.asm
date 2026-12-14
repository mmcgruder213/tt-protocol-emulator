; SPI controller, mode 0 (CPOL=0, CPHA=0), ~1 MHz at 50 MHz clock.
; SCK=P0, MOSI=P1, MISO=P2, CS=P3 (CS active low).
; Sends 0xA5 then 0x3C in one CS assertion; the second received
; byte is left in the shift/data register, readable over the host
; interface (command 0x02).
;
; Half period = 25 cycles. Loop body overhead is a few cycles, so
; the WAITs are trimmed to land near 1 MHz; exact rate is not
; critical for SPI targets, which are edge-driven.

.equ SCK  0
.equ MOSI 1
.equ MISO 2
.equ CS   3

        OUT   0b00001000        ; CS idle high, SCK low
        OD    0                 ; push-pull
        DIR   0b00001011        ; SCK, MOSI, CS outputs; MISO input
        WAIT  50
        CLR   CS                ; assert chip select
        WAIT  25
        LOAD  0xA5
        CALL  spi_byte
        LOAD  0x3C
        CALL  spi_byte
        WAIT  25
        SET   CS                ; release chip select
        HALT

; Exchange the byte in the shift register with the target, MSB
; first. Received bits shift in at the LSB, so on return the shift
; register holds the received byte.
spi_byte:
        SETCNT 8
bit_loop:
        OUTMSB MOSI             ; present next MOSI bit
        WAIT  22
        SET   SCK               ; rising edge: target samples MOSI
        WAIT  22
        SHIN  MISO              ; sample MISO before falling edge
        CLR   SCK               ; falling edge: target presents next bit
        DJNZ  bit_loop
        RET
