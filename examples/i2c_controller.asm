; I2C controller, ~100 kHz at 50 MHz clock.
; SDA=P0, SCL=P1, both open-drain (external pull-ups required).
; Writes data byte 0x3C to the target at 7-bit address 0x50,
; checking ACK after each byte. Halts with 0x01 in the data
; register on success, 0xEE on NACK; readable over the host
; interface (command 0x02).
;
; Bit period = 500 cycles (5 us low + 5 us high). WAITs are
; trimmed for loop overhead; I2C targets are edge-driven and
; tolerate wide timing variation.

.equ SDA 0
.equ SCL 1

        OUT   0b00000011        ; bus idle
        OD    0b00000011        ; both open-drain: 1 = release
        DIR   0b00000011        ; SDA, SCL outputs (open-drain)
        WAIT  500
        ; START: SDA falls while SCL high
        CLR   SDA
        WAIT  250
        CLR   SCL
        WAIT  250
        LOAD  0xA0              ; address 0x50, write
        CALL  i2c_byte
        CALL  i2c_ack
        JFLAG nack              ; flag=1 means SDA stayed high: NACK
        LOAD  0x3C              ; data byte
        CALL  i2c_byte
        CALL  i2c_ack
        JFLAG nack
        CALL  i2c_stop
        LOAD  0x01              ; success status
        HALT
nack:
        CALL  i2c_stop
        LOAD  0xEE              ; NACK status
        HALT

; Send the byte in the shift register, MSB first. SCL is low on
; entry and on exit.
i2c_byte:
        SETCNT 8
bit_loop:
        OUTMSB SDA              ; drive/release SDA per bit
        WAIT  124
        SET   SCL               ; release SCL high
        WAITPIN SCL, 1          ; honour clock stretching
        WAIT  249
        CLR   SCL               ; pull SCL low
        SHL                     ; next bit to MSB
        WAIT  121
        DJNZ  bit_loop
        RET

; Clock the ACK bit. Returns flag = SDA level (0 = ACK, 1 = NACK).
; SCL is low on entry and on exit.
i2c_ack:
        SET   SDA               ; release SDA for target ACK
        WAIT  125
        SET   SCL
        WAITPIN SCL, 1          ; honour clock stretching
        WAIT  125
        SHIN  SDA               ; sample ACK into flag
        WAIT  124
        CLR   SCL
        WAIT  250
        RET

; STOP: SDA rises while SCL high. SCL low on entry.
i2c_stop:
        CLR   SDA
        WAIT  250
        SET   SCL
        WAITPIN SCL, 1          ; honour clock stretching
        WAIT  250
        SET   SDA
        WAIT  500
        RET
