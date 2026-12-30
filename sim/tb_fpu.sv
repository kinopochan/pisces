`timescale 1ns/1ps
// 小数の回路 (rtl/fpu.sv) だけの自己検査。毎サイクル、でたらめな命令と値を入れ、emu/fp.h (sim/fpref.c) の答えとビットまで比べる
module tb_fpu;
  int SEED = 1;                             // +seed=
  parameter int N = 3000000;
  import "DPI-C" function int unsigned fpref(input int f, input int unsigned a, b, c);
  logic clk = 0, rst = 1; always #2 clk = ~clk;
  logic v_l = 0, v_s = 0, start = 0, sq = 0, soon, done;
  logic [7:0] f = 0; logic [127:0] a = 0, b = 0, c = 0, q; logic [31:0] dy;
  fpu dut (.*, .v_ld(1'b0), .v_sd(1'b0));
  fp_div dv (.clk, .rst, .start, .sq, .a(a[31:0]), .b(b[31:0]), .soon, .done, .y(dy));
  localparam logic [7:0] LL [0:15] = '{1, 2, 3, 4, 5, 6, 8'h20, 8'h21, 8'h22, 8'h23, 8'h28, 8'h29, 8'h2a, 8'h2b, 8'h30, 8'h31};
  localparam logic [7:0] SS [0:6] = '{8, 9, 8'h10, 8'h11, 8'h12, 8'h13, 8'h14};
  typedef struct packed { logic v; logic [7:0] f; logic [127:0] a, b, c; } job_t;
  job_t p [1:10], h;
  int errors = 0, n = 0, cnt [0:255], divs = 0, dt, near = 0;
  function automatic logic [31:0] rf(logic [31:0] o);        // 端の値と、相手 o に近い値を多めに
    logic [31:0] r = $urandom();
    case ($urandom_range(15))
      0: return {r[31], 31'd0};
      1: return {r[31], 8'hff, 23'd0};
      2: return {r[31], 8'hff, r[22:0]};
      3: return {r[31], 8'h00, r[22:0]};
      4: return {r[31], 8'(($urandom_range(1) == 0) ? 1 + $urandom_range(2) : 254 - $urandom_range(2)), r[22:0]};
      5: return {r[31], o[30:0]};
      6: return {r[31], o[30:23], r[22:0]};
      7: return {r[31], 8'(int'(o[30:23]) + $urandom_range(4) - 2), r[22:0]};
      8: return o + $urandom_range(4) - 2;
      9: return {r[31], 8'(127 + $urandom_range(40) - 5), r[22:0]};
      10: return {r[31], r[30:23], ($urandom_range(1) == 0) ? 23'd0 : 23'h7fffff};
      11: return {r[31], 8'(127 + $urandom_range(30) - 3), 23'(r[22:0] & (23'h7fffff << $urandom_range(23)))};
      12: return 32'($signed(r) >>> $urandom_range(31));
      default: return r;
    endcase
  endfunction
  function automatic logic [31:0] cancel(logic [31:0] x, y); // x*y を打ち消す近くの値
    logic [31:0] r = fpref(3, x, y, 0);
    r[31] = 1'($urandom()); r[30:0] = 31'(int'(r[30:0]) + $urandom_range(6) - 3);
    if ($urandom_range(2) == 0) r[30:23] = 8'(int'(r[30:23]) + $urandom_range(52) - 26);
    return r;
  endfunction
  task automatic look(job_t j, logic [127:0] g, int lanes);
    logic [31:0] e;
    for (int k = 0; k < lanes; k++) begin
      e = fpref(int'(j.f), j.a[32*k +: 32], j.b[32*k +: 32], j.c[32*k +: 32]); n++;
      if (g[32*k +: 32] !== e) begin errors++;
        if (errors < 12) $display("ERROR op %h a %h b %h c %h: %h / %h", j.f, j.a[32*k +: 32], j.b[32*k +: 32], j.c[32*k +: 32], g[32*k +: 32], e); end
    end
  endtask
  initial begin
    void'($value$plusargs("seed=%d", SEED)); void'($urandom(SEED));
    repeat (12) @(negedge clk); rst = 0;
    for (int i = 0; i < 256; i++) cnt[i] = 0;
    for (int i = 1; i <= 10; i++) p[i] = '0;
    for (int i = 0; i < N; i++) begin
      @(negedge clk);
      // p[k]: 今から k サイクル後に q に出るはずの命令
      h = p[1];
      if (h.v) look(h, q, 4); else if (q !== '0) begin errors++; if (errors < 12) $display("ERROR q not zero"); end
      for (int k = 1; k < 10; k++) p[k] = p[k+1];
      p[10] = '0;
      v_l = 0; v_s = 0; f = 8'($urandom());
      for (int k = 0; k < 4; k++) begin
        a[32*k +: 32] = rf($urandom()); b[32*k +: 32] = rf(a[32*k +: 32]); c[32*k +: 32] = ($urandom_range(1) == 0) ? cancel(a[32*k +: 32], b[32*k +: 32]) : rf(b[32*k +: 32]);
      end
      if ($urandom_range(7) != 0) begin
        if (!p[3].v && $urandom_range(3) == 0) begin v_s = 1; f = SS[$urandom_range(6)]; p[3] = '{1'b1, f, a, b, c}; end
        else begin v_l = 1; f = LL[$urandom_range(15)]; p[9] = '{1'b1, f, a, b, c}; end
        cnt[f]++;
      end
    end
    @(negedge clk) v_l = 0; v_s = 0;
    for (int i = 0; i < N / 30; i++) begin
      @(negedge clk);
      a[31:0] = rf($urandom()); b[31:0] = rf(a[31:0]); sq = 1'($urandom()); start = 1;
      if (sq && $urandom_range(3) != 0) a[31] = 0;
      h = '{1'b1, sq ? 8'h41 : 8'h40, a, b, c};
      @(negedge clk) start = 0; a = '1; b = '1; dt = 1;
      while (!soon) begin @(negedge clk); dt++; end
      repeat (7) @(negedge clk);
      look(h, 128'(dy), 1); divs++;
    end
    for (int i = 0; i < 16; i++) if (cnt[LL[i]] < N / 40) begin errors++; $display("ERROR few %h", LL[i]); end
    $display("%s seed %0d: %0d results, %0d divides (soon after %0d), errors %0d", errors == 0 ? "PASS" : "FAIL", SEED, n, divs, dt, errors);
    $finish;
  end
endmodule
