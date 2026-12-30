`timescale 1ns/1ps
// f64 の小数の回路 (rtl/fpu64.sv) だけの自己検査。毎サイクル、でたらめな命令と値を入れ、emu/fp.h の fp_opd (sim/fpref.c) の答えとビットまで比べる
module tb_fpu64;
  int SEED = 1;                             // +seed=
  parameter int N = 3000000;
  import "DPI-C" function longint unsigned fprefd(input int f, input longint unsigned a, b, c);
  logic clk = 0, rst = 1; always #2 clk = ~clk;
  logic v_l = 0, v_s = 0, start = 0, sq = 0, soon, done;
  logic [7:0] f = 0; logic [127:0] a = 0, b = 0, c = 0, q; logic [63:0] dy;
  logic [127:0] o, os;
  fpu64 dut (.*);
  always_ff @(posedge clk) q <= o | os;
  fp_div #(.E(11), .M(52)) dv (.clk, .rst, .start, .sq, .a(a[63:0]), .b(b[63:0]), .soon, .done, .y(dy));
  localparam logic [7:0] LL [0:15] = '{1, 2, 3, 4, 5, 6, 8'h20, 8'h21, 8'h22, 8'h23, 8'h28, 8'h29, 8'h2a, 8'h2b, 8'h24, 8'h25};
  localparam logic [7:0] SS [0:6] = '{8, 9, 8'h10, 8'h11, 8'h12, 8'h13, 8'h14};
  typedef struct packed { logic v; logic [7:0] f; logic [127:0] a, b, c; } job_t;
  job_t p [1:13], h;
  int errors = 0, n = 0, cnt [0:255], divs = 0, dt, near = 0;
  function automatic logic [63:0] rf(logic [63:0] o);        // 端の値と、相手 o に近い値を多めに
    logic [63:0] r = {$urandom(), $urandom()};
    case ($urandom_range(17))
      0: return {r[63], 63'd0};
      1: return {r[63], 11'h7ff, 52'd0};
      2: return {r[63], 11'h7ff, r[51:0]};
      3: return {r[63], 11'h000, r[51:0]};
      4: return {r[63], 11'(($urandom_range(1) == 0) ? 1 + $urandom_range(2) : 2046 - $urandom_range(2)), r[51:0]};
      5: return {r[63], o[62:0]};
      6: return {r[63], o[62:52], r[51:0]};
      7: return {r[63], 11'(int'(o[62:52]) + $urandom_range(4) - 2), r[51:0]};
      8: return o + 64'($urandom_range(4)) - 64'd2;
      9: return {r[63], 11'(1023 + $urandom_range(75) - 5), r[51:0]};
      10: return {r[63], r[62:52], ($urandom_range(1) == 0) ? 52'd0 : '1};
      11: return {r[63], 11'(1023 + $urandom_range(60) - 3), r[51:0] & (52'hfffffffffffff << $urandom_range(52))};
      12: return 64'($signed(r) >>> $urandom_range(63));
      13: return {r[63], 11'(1023 - 127 + $urandom_range(260) - 3), r[51:0] & (($urandom_range(1) == 0) ? '1 : 52'hfffffe0000000 | (52'd1 << $urandom_range(29)))};   // f32 の範囲と、丸めのまん中
      14: return {rs($urandom()), rs($urandom())};
      default: return r;
    endcase
  endfunction
  function automatic logic [31:0] rs(logic [31:0] r);        // f32 の端の値
    case ($urandom_range(4))
      0: return {r[31], 8'hff, ($urandom_range(1) == 0) ? 23'd0 : r[22:0]};
      1: return {r[31], 8'h00, ($urandom_range(1) == 0) ? 23'd0 : r[22:0]};
      default: return r;
    endcase
  endfunction
  function automatic logic [63:0] cancel(logic [63:0] x, y); // x*y を打ち消す近くの値
    logic [63:0] r = fprefd(3, x, y, 0);
    r[63] = 1'($urandom()); r[62:0] = r[62:0] + 63'($urandom_range(6)) - 63'd3;
    if ($urandom_range(2) == 0) r[62:52] = 11'(int'(r[62:52]) + $urandom_range(112) - 56);
    return r;
  endfunction
  function automatic logic [127:0] ref_(job_t j);
    logic [63:0] e0, e1;
    if (j.f == 8'h24) return {fprefd(36, 64'(j.a[63:32]), 0, 0), fprefd(36, 64'(j.a[31:0]), 0, 0)};
    e0 = fprefd(int'(j.f), j.a[63:0], j.b[63:0], j.c[63:0]); e1 = fprefd(int'(j.f), j.a[127:64], j.b[127:64], j.c[127:64]);
    return j.f == 8'h25 ? {64'd0, e1[31:0], e0[31:0]} : {e1, e0};
  endfunction
  task automatic look(job_t j, logic [127:0] g, int lanes);
    logic [127:0] e = ref_(j);
    for (int k = 0; k < lanes; k++) begin
      n++;
      if (g[64*k +: 64] !== e[64*k +: 64]) begin errors++;
        if (errors < 12) $display("ERROR op %h a %h b %h c %h: %h / %h", j.f, j.a[64*k +: 64], j.b[64*k +: 64], j.c[64*k +: 64], g[64*k +: 64], e[64*k +: 64]); end
    end
  endtask
  initial begin
    void'($value$plusargs("seed=%d", SEED)); void'($urandom(SEED));
    repeat (12) @(negedge clk); rst = 0;
    for (int i = 0; i < 256; i++) cnt[i] = 0;
    for (int i = 1; i <= 13; i++) p[i] = '0;
    for (int i = 0; i < N; i++) begin
      @(negedge clk);
      // p[k]: 今から k サイクル後に q に出るはずの命令
      h = p[1];
      if (h.v) look(h, q, 2); else if (q !== '0) begin errors++; if (errors < 12) $display("ERROR q not zero"); end
      for (int k = 1; k < 13; k++) p[k] = p[k+1];
      p[13] = '0;
      v_l = 0; v_s = 0; f = 8'($urandom());
      for (int k = 0; k < 2; k++) begin
        a[64*k +: 64] = rf({$urandom(), $urandom()}); b[64*k +: 64] = rf(a[64*k +: 64]); c[64*k +: 64] = ($urandom_range(1) == 0) ? cancel(a[64*k +: 64], b[64*k +: 64]) : rf(b[64*k +: 64]);
      end
      if ($urandom_range(7) != 0) begin
        if (!p[3].v && $urandom_range(3) == 0) begin v_s = 1; f = SS[$urandom_range(6)]; p[3] = '{1'b1, f, a, b, c}; end
        else begin v_l = 1; f = LL[$urandom_range(15)]; p[12] = '{1'b1, f, a, b, c}; end
        cnt[f]++;
      end
    end
    @(negedge clk) v_l = 0; v_s = 0;
    for (int i = 0; i < N / 30; i++) begin
      @(negedge clk);
      a[63:0] = rf({$urandom(), $urandom()}); b[63:0] = rf(a[63:0]); sq = 1'($urandom()); start = 1;
      if (sq && $urandom_range(3) != 0) a[63] = 0;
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
