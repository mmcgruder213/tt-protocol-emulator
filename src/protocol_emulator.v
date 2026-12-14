/*
 * Programmable protocol emulator core for Tiny Tapeout (IHP CMOS5L).
 *
 * A small sequencer executes 16-bit instructions from a 64-word program
 * memory loaded over a host SPI-like interface. Programs bit-bang
 * protocols (UART, SPI, I2C, ...) on 8 bidirectional pins with per-pin
 * direction and open-drain control, so the chip can be reprogrammed
 * after fabrication for protocols that do not exist yet.
 *
 * See docs/architecture.md for the ISA and host protocol.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_mmcgruder_protocol_emulator (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high)
    input  wire       ena,      // always 1 when the design is powered
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // ------------------------------------------------------------------
  // Pin assignments
  //   ui_in[0] LOAD_SCK    host load clock (SPI mode 0, < clk/8)
  //   ui_in[1] LOAD_MOSI   host load data in
  //   ui_in[2] LOAD_CS_N   host load chip select, active low
  //   ui_in[3] START       rising edge starts execution at PC=0
  //   ui_in[4] STOP        rising edge halts, PC=0, pins become inputs
  //   uo_out[0] RUNNING, [1] DONE, [2] LOAD_MISO, [3] FLAG, [7:4] PC[3:0]
  //   uio[7:0]  protocol pins P0..P7
  // ------------------------------------------------------------------

  // Synchronizers for asynchronous inputs (host interface + start/stop).
  reg [2:0] sck_sync, mosi_sync, cs_sync, start_sync, stop_sync;
  reg [7:0] pin_sync0, pin_sync1;
  always @(posedge clk) begin
    sck_sync   <= {sck_sync[1:0], ui_in[0]};
    mosi_sync  <= {mosi_sync[1:0], ui_in[1]};
    cs_sync    <= {cs_sync[1:0], ui_in[2]};
    start_sync <= {start_sync[1:0], ui_in[3]};
    stop_sync  <= {stop_sync[1:0], ui_in[4]};
    pin_sync0  <= uio_in;
    pin_sync1  <= pin_sync0;
  end
  wire sck_rise   = sck_sync[2:1] == 2'b01;
  wire sck_fall   = sck_sync[2:1] == 2'b10;
  wire cs_active  = ~cs_sync[1];
  wire start_edge = start_sync[2:1] == 2'b01;
  wire stop_edge  = stop_sync[2:1] == 2'b01;
  wire [7:0] pin_in = pin_sync1;

  // ------------------------------------------------------------------
  // Sequencer state
  // ------------------------------------------------------------------
  reg [15:0] prog_mem [0:63];   // instruction memory (not reset)
  reg [5:0]  pc;
  reg [5:0]  link;              // 1-deep call return address
  reg [7:0]  shift_reg;         // data / shift register
  reg [7:0]  cnt;               // loop counter
  reg        flag;
  reg [7:0]  pin_out;
  reg [7:0]  pin_dir;           // 1 = output
  reg [7:0]  pin_od;            // 1 = open-drain (drive low only)
  reg        running;
  reg        done;
  reg [11:0] wait_cnt;          // remaining WAIT cycles
  reg        waiting;

  wire [15:0] instr = prog_mem[pc];
  wire [3:0]  opcode = instr[15:12];
  wire [11:0] imm12  = instr[11:0];
  wire [7:0]  imm8   = instr[7:0];
  wire [5:0]  addr6  = instr[5:0];
  wire [2:0]  pin_sel = instr[2:0];

  // Open-drain pins only drive when the output value is 0.
  assign uio_out = pin_out;
  assign uio_oe  = pin_dir & (~pin_od | ~pin_out);

  // ------------------------------------------------------------------
  // Host load interface (SPI mode 0 slave)
  //   Command 0x01: write program. Following bytes are 16-bit words,
  //                 MSB first, auto-incrementing from address 0.
  //   Command 0x02: read status. Host clocks 3 dummy bytes; MISO
  //                 returns {RUNNING,DONE,6'b0}, shift_reg, PC.
  //   Loading is ignored while the sequencer is running.
  // ------------------------------------------------------------------
  reg [7:0]  host_shift;
  reg [2:0]  host_bit_cnt;
  reg [7:0]  host_cmd;
  reg        host_cmd_valid;
  reg [7:0]  host_hi_byte;
  reg        host_have_hi;
  reg [5:0]  host_addr;
  reg [1:0]  host_rd_idx;
  reg [7:0]  host_rd_byte;
  reg        miso;

  wire [7:0] status_byte = {running, done, 6'b0};

  always @(posedge clk) begin
    if (!rst_n) begin
      host_shift     <= 8'b0;
      host_bit_cnt   <= 3'b0;
      host_cmd       <= 8'b0;
      host_cmd_valid <= 1'b0;
      host_hi_byte   <= 8'b0;
      host_have_hi   <= 1'b0;
      host_addr      <= 6'b0;
      host_rd_idx    <= 2'b0;
      host_rd_byte   <= 8'b0;
      miso           <= 1'b0;
    end else if (!cs_active) begin
      // Chip select released: reset the byte framing.
      host_bit_cnt   <= 3'b0;
      host_cmd_valid <= 1'b0;
      host_have_hi   <= 1'b0;
      host_addr      <= 6'b0;
      host_rd_idx    <= 2'b0;
      miso           <= 1'b0;
    end else begin
      if (sck_rise) begin
        host_shift <= {host_shift[6:0], mosi_sync[1]};
        if (host_bit_cnt == 3'd7) begin
          host_bit_cnt <= 3'b0;
          if (!host_cmd_valid) begin
            host_cmd       <= {host_shift[6:0], mosi_sync[1]};
            host_cmd_valid <= 1'b1;
            host_rd_idx    <= 2'b0;
          end else if (host_cmd == 8'h01 && !running) begin
            if (!host_have_hi) begin
              host_hi_byte <= {host_shift[6:0], mosi_sync[1]};
              host_have_hi <= 1'b1;
            end else begin
              prog_mem[host_addr] <= {host_hi_byte, host_shift[6:0], mosi_sync[1]};
              host_addr    <= host_addr + 6'd1;
              host_have_hi <= 1'b0;
            end
          end
        end else begin
          host_bit_cnt <= host_bit_cnt + 3'd1;
        end
      end
      if (sck_fall && host_cmd_valid && host_cmd == 8'h02) begin
        // Shift out status, then shift_reg, then PC, MSB first.
        if (host_bit_cnt == 3'd0) begin
          case (host_rd_idx)
            2'd0: host_rd_byte <= status_byte;
            2'd1: host_rd_byte <= shift_reg;
            default: host_rd_byte <= {2'b0, pc};
          endcase
          host_rd_idx <= host_rd_idx + 2'd1;
          miso <= (host_rd_idx == 2'd0) ? status_byte[7] :
                  (host_rd_idx == 2'd1) ? shift_reg[7] : 1'b0;
        end else begin
          host_rd_byte <= {host_rd_byte[6:0], 1'b0};
          miso <= host_rd_byte[6];
        end
      end
    end
  end

  assign uo_out = {pc[3:0], flag, miso, done, running};

  // ------------------------------------------------------------------
  // Sequencer execution. Most instructions take 1 cycle; WAIT imm
  // takes imm cycles; WAITPIN stalls until the pin reaches the level.
  // ------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      pc        <= 6'b0;
      link      <= 6'b0;
      shift_reg <= 8'b0;
      cnt       <= 8'b0;
      flag      <= 1'b0;
      pin_out   <= 8'b0;
      pin_dir   <= 8'b0;
      pin_od    <= 8'b0;
      running   <= 1'b0;
      done      <= 1'b0;
      wait_cnt  <= 12'b0;
      waiting   <= 1'b0;
    end else if (stop_edge) begin
      running <= 1'b0;
      done    <= 1'b0;
      waiting <= 1'b0;
      pc      <= 6'b0;
      pin_dir <= 8'b0;
    end else if (start_edge && !running) begin
      running <= 1'b1;
      done    <= 1'b0;
      waiting <= 1'b0;
      pc      <= 6'b0;
    end else if (running) begin
      if (waiting) begin
        if (wait_cnt <= 12'd1) begin
          waiting <= 1'b0;
          pc      <= pc + 6'd1;
        end else begin
          wait_cnt <= wait_cnt - 12'd1;
        end
      end else begin
        case (opcode)
          4'h0: begin  // NOP / RET / CALL
            if (imm12 == 12'd1) begin
              pc <= link;                       // RET
            end else if (imm12[11:10] == 2'b10) begin
              link <= pc + 6'd1;                // CALL addr6
              pc   <= addr6;
            end else begin
              pc <= pc + 6'd1;                  // NOP
            end
          end
          4'h1: begin pin_out <= imm8; pc <= pc + 6'd1; end  // OUT
          4'h2: begin pin_dir <= imm8; pc <= pc + 6'd1; end  // DIR
          4'h3: begin pin_od  <= imm8; pc <= pc + 6'd1; end  // OD
          4'h4: begin                                        // WAIT
            if (imm12 <= 12'd1) begin
              pc <= pc + 6'd1;
            end else begin
              wait_cnt <= imm12 - 12'd1;
              waiting  <= 1'b1;
            end
          end
          4'h5: begin                                        // WAITPIN
            if (pin_in[instr[11:9]] == instr[8])
              pc <= pc + 6'd1;
          end
          4'h6: pc <= addr6;                                // JMP
          4'h7: pc <= flag ? addr6 : pc + 6'd1;             // JFLAG
          4'h8: pc <= flag ? pc + 6'd1 : addr6;             // JNFLAG
          4'h9: begin shift_reg <= imm8; pc <= pc + 6'd1; end  // LOAD
          4'hA: begin                                        // SHL/SHR
            if (instr[0]) begin
              flag      <= shift_reg[0];
              shift_reg <= {1'b0, shift_reg[7:1]};
            end else begin
              flag      <= shift_reg[7];
              shift_reg <= {shift_reg[6:0], 1'b0};
            end
            pc <= pc + 6'd1;
          end
          4'hB: begin                                        // SHIN/SHINR
            flag <= pin_in[pin_sel];
            if (instr[3])
              shift_reg <= {pin_in[pin_sel], shift_reg[7:1]};
            else
              shift_reg <= {shift_reg[6:0], pin_in[pin_sel]};
            pc <= pc + 6'd1;
          end
          4'hC: begin cnt <= imm8; pc <= pc + 6'd1; end     // SETCNT
          4'hD: begin                                        // DJNZ
            cnt <= cnt - 8'd1;
            pc  <= (cnt != 8'd1) ? addr6 : pc + 6'd1;
          end
          4'hE: begin                                        // PINOP
            case (instr[11:10])
              2'b00: pin_out[pin_sel] <= 1'b1;              // SET
              2'b01: pin_out[pin_sel] <= 1'b0;              // CLR
              2'b10: pin_out[pin_sel] <= flag;              // OUTFLAG
              2'b11: pin_out[pin_sel] <= shift_reg[7];      // OUTMSB
            endcase
            pc <= pc + 6'd1;
          end
          4'hF: begin                                        // HALT
            running <= 1'b0;
            done    <= 1'b1;
          end
          default: pc <= pc + 6'd1;
        endcase
      end
    end
  end

  wire _unused = &{ena, ui_in[7:5], 1'b0};

endmodule

`default_nettype wire
