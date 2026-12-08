`timescale 1ns/1ps
module rvv_tb;
  logic clk = 0;
  logic rst_n = 0;
  logic ext_wr_en = 0;
  logic [9:0] ext_addr = 0;
  logic [31:0] ext_wdata = 0;
  logic [31:0] ext_rdata;
  logic done_o, err_o, uart_tx_o;

  always #5 clk <= ~clk;

  to2610_rvv dut (.*);

  task automatic wr_word(input int word_idx, input logic [31:0] val);
    @(negedge clk);
    ext_wr_en = 1;
    ext_addr  = word_idx[9:0];
    ext_wdata = val;
    @(posedge clk);
    #1;
    ext_wr_en = 0;
  endtask

  task automatic rd_word(input int word_idx, output logic [31:0] val);
    @(negedge clk);
    ext_addr = word_idx[9:0];
    #1;
    val = ext_rdata;
  endtask

  // RV64 + RVV 1.0 machine code:
  // addi x10, x0, 4       -> 0x00400513 (a0 = 4)
  // addi x11, x0, 0x100   -> 0x10000593 (a1 = src A @ byte 0x100, word 0x40)
  // addi x12, x0, 0x120   -> 0x12000613 (a2 = src B @ byte 0x120, word 0x48)
  // addi x13, x0, 0x140   -> 0x14000693 (a3 = dst C @ byte 0x140, word 0x50)
  // vsetvli x5, x10, e32  -> 0x010572d7 (funct3=111, opcode=0x57, rs1=10, rd=5, zimm=0x010)
  // vle32.v v1, (x11)     -> 0x0205e087 (funct3=110, opcode=0x07, rs1=11, vd=1)
  // vle32.v v2, (x12)     -> 0x02066107 (funct3=110, opcode=0x07, rs1=12, vd=2)
  // vadd.vv v3, v1, v2    -> 0x002081d7 (funct6=000000, vm=1, vs2=2, vs1=1, funct3=000, vd=3, op=0x57)
  // vmacc.vv v3, v1, v2   -> 0xb620a1d7 (funct6=101101, vm=1, vs2=2, vs1=1, funct3=010, vd=3, op=0x57)
  // vse32.v v3, (x13)     -> 0x0206e1a7 (funct3=110, opcode=0x27, rs1=13, vs3=3)
  // ebreak                -> 0x00100073
  initial begin
    logic [31:0] got [0:3];
    wr_word(0, 32'h00400513);
    wr_word(1, 32'h10000593);
    wr_word(2, 32'h12000613);
    wr_word(3, 32'h14000693);
    wr_word(4, 32'h010572d7);
    wr_word(5, 32'h0205e087);
    wr_word(6, 32'h02066107);
    wr_word(7, 32'h002081d7);
    wr_word(8, 32'hb620a1d7);
    wr_word(9, 32'h0206e1a7);
    wr_word(10, 32'h00100073);

    // Input vector A = [1, 2, 3, 4] at word 0x40
    wr_word(64, 32'd1); wr_word(65, 32'd2); wr_word(66, 32'd3); wr_word(67, 32'd4);
    // Input vector B = [10, 20, 30, 40] at word 0x48
    wr_word(72, 32'd10); wr_word(73, 32'd20); wr_word(74, 32'd30); wr_word(75, 32'd40);

    @(negedge clk);
    rst_n = 1;

    for (int cyc = 0; cyc < 500; cyc++) begin
      @(posedge clk);
      if (done_o) break;
    end
    if (!done_o || err_o) begin
      $display("FAIL to2610-rvv: done=%b err=%b", done_o, err_o);
      $finish(1);
    end
    for (int i = 0; i < 4; i++) rd_word(80 + i, got[i]);
    if (got[0] !== 32'd21 || got[1] !== 32'd62 || got[2] !== 32'd123 || got[3] !== 32'd204) begin
      $display("FAIL to2610-rvv: got [%0d, %0d, %0d, %0d]", got[0], got[1], got[2], got[3]);
      $finish(1);
    end
    $display("PASS to2610-rvv: RVV vadd.vv + vmacc.vv [%0d, %0d, %0d, %0d] verified", got[0], got[1], got[2], got[3]);
    $finish(0);
  end
endmodule
