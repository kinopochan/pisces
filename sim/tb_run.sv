// tb_run.sv -- プログラム1本を回路のシミュレーションで走らせる、いちばん小さい機械: CPU + メモリ 1MB
//   Vtb_run +prog=プログラム.mem    番地 0 から走る。I/O の約束は emu/emu.c と同じ (+0x00 に書くと1文字出す、+0x10 に書くと終わる、+0x20 を読むとサイクル数)
//   CPU を何かにつなぐときの見本にもなる
`timescale 1ns/1ps
`default_nettype none
module tb_run;
  parameter int LAT = 30;                                      // メモリが返し始めるまでのサイクル
  logic clk = 0, rst = 1; always #2 clk = ~clk;
  logic         io_we, io_re, m_valid, m_we, m_rvalid, m_rpop;
  logic [39:0]  io_addr, io_raddr, m_addr;
  logic [15:0]  io_be;
  logic [127:0] io_data, m_wdata, m_rdata;
  logic [63:0]  io_rdata;
  int_core u_core (
    .clk, .rst, .i_irq(7'd0), .o_irq_ack(), .o_irq_n(),
    .fi_we(1'b0), .fd_we(1'b0), .f_addr(40'd0), .f_data(128'd0),               // リセット中にキャッシュへ流し込む口は使わない。全部メモリから補充する
    .o_valid(), .o_imiss(), .o_dmiss(), .o_rd(), .o_data(),
    .io_we, .io_addr, .io_be, .io_data, .io_re, .io_raddr, .io_rdata,
    .m_valid, .m_ready(~busy), .m_we, .m_addr, .m_wdata, .m_rvalid, .m_rdata, .m_rpop,
    .x_req(), .x_we(), .x_lock(), .x_addr(), .x_be(), .x_wdata(), .x_ack(1'b1), .x_rdata(128'd0));

  logic [31:0]  init [0:262143];
  logic [127:0] ram  [0:65535];                                // 1MB。それより上は折り返す
  logic         busy = 0; int wait_ = 0; logic [1:0] beat; logic [15:0] ra;
  assign m_rvalid = busy && wait_ == 0;
  assign m_rdata  = ram[ra + 16'(beat)];
  always_ff @(posedge clk) begin
    if (m_valid & ~busy) begin
      if (m_we) ram[m_addr[19:4]] <= m_wdata;                  // 書き: 16バイト
      else begin busy <= 1; wait_ <= LAT; beat <= 0; ra <= m_addr[19:4]; end            // 読み: 64バイトを4回で
    end
    if (busy && wait_ != 0) wait_ <= wait_ - 1;
    if (m_rvalid & m_rpop) begin beat <= beat + 1; if (beat == 3) busy <= 0; end
  end
  longint cycles = 0;
  always_ff @(posedge clk) if (!rst) begin
    cycles <= cycles + 1;
    if (io_re) io_rdata <= io_raddr[7:0] == 8'h20 ? 64'(cycles) : '0;           // I/O の読み出しは、次のサイクルに返す
    if (io_we && io_addr[39:38] == 2'b10) begin
      if (io_addr[7:0] == 8'h00) $write("%c", io_data[7:0]);
      if (io_addr[7:0] == 8'h10) begin $display("-- exit %0d, %0d cycles", io_data[7:0], cycles); $finish; end
    end
    if (cycles == 64'd100_000_000) begin $display("-- timeout"); $finish; end
  end
  initial begin
    string p;
    if (!$value$plusargs("prog=%s", p)) begin $display("+prog=FILE.mem"); $finish; end
    for (int i = 0; i < 262144; i++) init[i] = 0;
    $readmemh(p, init);
    for (int i = 0; i < 65536; i++) ram[i] = {init[4*i+3], init[4*i+2], init[4*i+1], init[4*i]};
    repeat (8) @(negedge clk);
    rst = 0;
  end
endmodule
`default_nettype wire
