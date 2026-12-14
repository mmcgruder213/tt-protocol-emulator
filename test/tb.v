`default_nettype none
`timescale 1ns / 1ps

/* Testbench for the protocol emulator. Models the bidirectional
 * protocol pins as a bus with pull-ups: the DUT drives a pin when
 * uio_oe is high, the cocotb test can drive pins via ext_oe/ext_out,
 * and undriven pins read as 1 (pull-up, as I2C/UART idle require).
 */
module tb ();

  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg [7:0] ext_out;
  reg [7:0] ext_oe;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire [7:0] uio_bus;

  genvar i;
  generate
    for (i = 0; i < 8; i = i + 1) begin : bus_model
      assign uio_bus[i] = uio_oe[i] ? uio_out[i] :
                          ext_oe[i] ? ext_out[i] : 1'b1;
    end
  endgenerate

  tt_um_mmcgruder_protocol_emulator user_project (
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_bus),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

endmodule
