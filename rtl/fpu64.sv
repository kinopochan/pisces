// fpu64.sv -- f64 x 2 の小数。正解は emu/fp.h の fp_opd (癖は f32 と同じ: とても小さい数は 0、NaN は1種類、旗なし)
//   長い道 (結果まで 13): 足す 引く 掛ける 積和、整数との変換、丸め、f32 との変換。毎サイクル出せる
//   短い道 (結果まで 4): 符号、比べる、最小最大。割り算と平方根は fpu.sv の fp_div を E=11 M=52 で使う
// 段の番号 s1.. は、入力のサイクルを 0 としたレジスタの段
`default_nettype none
// 積和の1本。窓 162bit: 積は [106:1]、[0] は「下に何かある」の印、c は [161:109] から右へずらす
module fd_lane (
  input  wire logic        clk, v,
  input  wire logic [7:0]  f,
  input  wire logic [63:0] a, b, c,
  output logic      [63:0] y                // s11 から組み合わせ
);
  // ---- s1: ほどく。足し算は a * 1 + b
  logic [11:1] vv;
  logic [52:0] ma, mb, mc;
  logic [10:0] ea, eb, ec;
  logic        ps, cs, na, nb, nc, s_i2f, s_f2i, s_un, s_mac, s_rnd;
  logic [1:0]  s_md;
  logic [63:0] ra;
  wire logic   add = (f == 8'h01) | (f == 8'h02), mul = (f == 8'h03);
  wire logic [63:0] b_ = add ? {12'h3ff, 52'd0} : b;
  wire logic [63:0] c_ = f[5] ? a : add ? {b[63] ^ f[1], b[62:0]} : mul ? {a[63] ^ b[63], 63'd0} : {c[63] ^ (f[1] & f[2]), c[62:0]};
  always_ff @(posedge clk) begin
    ra <= a;
    ma <= {|a[62:52], a[51:0]}; mb <= {|b_[62:52], b_[51:0]}; mc <= {|c_[62:52], c_[51:0]};
    ea <= a[62:52]; eb <= b_[62:52]; ec <= c_[62:52];
    ps <= a[63] ^ b_[63] ^ (f[2] & f[0]);
    cs <= c_[63];
    na <= |a[51:0]; nb <= |b_[51:0]; nc <= |c_[51:0];
    s_mac <= ~f[5];
    s_i2f <= f[5] & ~f[3] & ~f[2] & ~f[1];
    s_f2i <= f[5] & ~f[3] & ~f[2] & f[1];
    s_rnd <= f[5] & f[3];
    s_un  <= f[0];
    s_md  <= f[1:0];
    vv <= {vv[10:1], v};
  end
  wire logic za = ~ma[52], zb = ~mb[52], zc = ~mc[52], fa = &ea, fb = &eb, fc = &ec;
  wire logic pinf = fa | fb;
  wire logic nan  = (fa & na) | (fb & nb) | (fc & nc) | (fa & ~na & zb) | (fb & ~nb & za) | (pinf & fc & (ps ^ cs));

  // ---- s2, s3: 掛け算。a を 18 18 17、b を 14 13 13 13 に切った 12 個
  (* use_dsp = "yes" *) logic [31:0] m [0:2][0:3];
  logic [31:0] p [0:2][0:3];
  wire logic [17:0] ac [0:2];
  wire logic [13:0] bc [0:3];
  assign ac[0] = ma[17:0]; assign ac[1] = ma[35:18]; assign ac[2] = {1'b0, ma[52:36]};
  assign bc[0] = mb[13:0]; assign bc[1] = {1'b0, mb[26:14]}; assign bc[2] = {1'b0, mb[39:27]}; assign bc[3] = {1'b0, mb[52:40]};
  always_ff @(posedge clk) for (int i = 0; i < 3; i++) for (int j = 0; j < 4; j++) begin m[i][j] <= ac[i] * bc[j]; p[i][j] <= m[i][j]; end
  // 重ならないものをつなぐと6本。6本 -> 3本 -> 2本 (桁上げは伝えない)
  wire logic [105:0] g0 = {13'd0, p[2][2][29:0], p[1][1][30:0], p[0][0]};
  wire logic [105:0] g1 = {p[2][3][29:0], p[1][2][30:0], p[0][1][30:0], 14'd0};
  wire logic [105:0] g2 = {17'd0, p[1][3][30:0], p[0][2][30:0], 27'd0};
  wire logic [105:0] g3 = {26'd0, p[2][1][29:0], p[1][0], 18'd0};
  wire logic [105:0] g4 = {35'd0, p[0][3][30:0], 40'd0};
  wire logic [105:0] g5 = {39'd0, p[2][0][30:0], 36'd0};
  logic [105:0] k1, k2, k4;
  always_comb for (int i = 0; i < 106; i++)
    {k4[i], k2[i], k1[i]} = 3'(g0[i]) + 3'(g1[i]) + 3'(g2[i]) + 3'(g3[i]) + 3'(g4[i]) + 3'(g5[i]);
  wire logic [105:0] h2 = {k2[104:0], 1'b0}, h4 = {k4[103:0], 2'b00};

  // ---- s2..s5: c をずらす量、ずらす
  logic signed [12:0] ep2, ec2, eu3, eu4, eu5, eu6, eu7, eu8, eu9, e10;
  wire logic signed [12:0] dd = ep2 + 13'sd56 - ec2;
  logic [7:0]   sh3;
  logic [4:0]   sh4;
  logic [52:0]  mc2, mc3, lost4;
  logic [161:0] cw4, cw5;
  logic         st5, pz2, pz3;
  logic [105:0] ps4_, pc4_, ps5_, pc5_;
  logic         sub2, sub3, sub4, sub5, sub6, un2, un3, un4, un5, i2f2, i2f3, i2f4, i2f5;
  logic         ps2, ps3, ps4, ps5, ps6, cs2, cs3, cs4, cs5, cs6, sg7, sg8, sg9, sg10, sg11;
  logic [10:2]  spn, spi, sps;               // 特別な答え: ある / 無限大か / 符号
  logic [63:0]  ra2, ra3, ra4, ra5;
  wire logic [161:0] cs4_ = cw4 >> sh4;
  always_ff @(posedge clk) begin
    ep2 <= s_f2i ? 13'sd1030 : s_i2f ? 13'sd1127 : (za | zb) ? -13'sd2000 : $signed({2'd0, ea}) + $signed({2'd0, eb}) - 13'sd1023;   // 整数へ: 7 + 1023 / 整数から: 104 + 1023
    ec2 <= s_i2f ? 13'sd0 : $signed({2'd0, ec});
    mc2 <= {53{mc[52]}} & mc;
    {ps2, cs2} <= s_i2f ? 2'b10 : {ps, cs};
    sub2 <= s_i2f | (ps ^ cs);
    {i2f2, un2} <= {s_i2f, s_un};
    pz2 <= s_i2f | za | zb;
    spn <= {spn[9:2], s_mac & (nan | pinf | fc)}; spi <= {spi[9:2], ~nan}; sps <= {sps[9:2], pinf ? ps : cs};
    // s3
    eu3 <= dd[12] ? ec2 - 13'sd56 : ep2;
    sh3 <= dd[12] ? 8'd0 : (dd > 13'sd163) ? 8'd163 : dd[7:0];
    mc3 <= mc2; pz3 <= pz2;
    // s4: 32 ごと / s5: 残り
    cw4 <= {mc3, 109'd0} >> {sh3[7:5], 5'd0}; sh4 <= sh3[4:0];
    for (int i = 0; i < 53; i++) lost4[i] <= mc3[i] & (8'(i) + 8'd109 < sh3);
    if (pz3) begin ps4_ <= '0; pc4_ <= '0; end
    else begin ps4_ <= k1 ^ h2 ^ h4; pc4_ <= {(k1[104:0] & h2[104:0]) | (k1[104:0] & h4[104:0]) | (h2[104:0] & h4[104:0]), 1'b0}; end
    cw5 <= cs4_;
    ps5_ <= ps4_; pc5_ <= pc4_;
    {eu5, eu4} <= {eu4, eu3};
    {sub5, sub4, sub3} <= {sub4, sub3, sub2}; {i2f5, i2f4, i2f3} <= {i2f4, i2f3, i2f2}; {un5, un4, un3} <= {un4, un3, un2};
    {ps5, ps4, ps3} <= {ps4, ps3, ps2}; {cs5, cs4, cs3} <= {cs4, cs3, cs2};
    ra2 <= ra; ra3 <= ra2; ra4 <= ra3; ra5 <= ra4;
  end
  // ---- s6: 54bit ずつ、下からの桁上げがない / ある の両方 / s7: 選ぶ。引いて負なら、反対向きの引き算 = 桁上げなしの答えの反転
  //   足す相手 cx は、反転まで s5 で済ませておく
  wire logic         isg4 = i2f4 & ~un4 & ra4[63];
  logic [161:0] cx;
  logic         isg;
  always_ff @(posedge clk) begin
    cx  <= (i2f4 ? {{97{isg4}}, ra4, 1'b0} : {cs4_[161:1], cs4_[0] | (|lost4)}) ^ {162{sub4}};
    isg <= isg4;
  end
  wire logic [161:0] pa  = {55'd0, ps5_, 1'b0}, pb = {55'd0, pc5_, 1'b0};
  wire logic [161:0] ax  = pa ^ pb ^ cx, ay = {(pa[160:0] & pb[160:0]) | (pa[160:0] & cx[160:0]) | (pb[160:0] & cx[160:0]), 1'b0};
  logic [54:0]  n0 [0:2], n1 [0:2];
  logic         isg6;
  wire logic c01 = n0[0][54], c11 = n1[0][54];                                   // 下からの桁上げが 0 / 1 のときの、2つ目へ
  wire logic c02 = c01 ? n1[1][54] : n0[1][54], c12 = c11 ? n1[1][54] : n0[1][54];
  wire logic c13 = c12 ? n1[2][54] : n0[2][54];
  wire logic ng = sub6 & ~(isg6 ^ c13);
  wire logic up = sub6 & ~ng;                                                    // 桁上げありの方を使う
  wire logic s1_ = up ? c11 : c01, s2_ = up ? c12 : c02;
  logic [161:0] v7, v8;
  logic [161:0] v9;
  logic [8:0]   nz8;
  logic [4:0]   lz8 [0:8], lz9;
  logic         z9, z10;
  function automatic logic [4:0] f_lz(logic [17:0] t);
    f_lz = 5'd17;
    for (int i = 0; i < 18; i++) if (t[i]) f_lz = 5'(17 - i);
  endfunction
  always_ff @(posedge clk) begin
    for (int k = 0; k < 3; k++) begin
      n0[k] <= {1'b0, ax[54*k +: 54]} + {1'b0, ay[54*k +: 54]};
      n1[k] <= {1'b0, ax[54*k +: 54]} + {1'b0, ay[54*k +: 54]} + 55'd1;
    end
    {eu6, sub6, ps6, cs6, isg6} <= {eu5, sub5, ps5, cs5, isg};
    v7[53:0]    <= (up  ? n1[0][53:0] : n0[0][53:0]) ^ {54{ng}};
    v7[107:54]  <= (s1_ ? n1[1][53:0] : n0[1][53:0]) ^ {54{ng}};
    v7[161:108] <= (s2_ ? n1[2][53:0] : n0[2][53:0]) ^ {54{ng}};
    sg7 <= ng ? cs6 : ps6; eu7 <= eu6;
    // s8: 上から続く 0 を 18bit ごとに数える / s9: 18bit 単位で寄せる
    v8 <= v7; sg8 <= sg7; eu8 <= eu7;
    for (int g = 0; g < 9; g++) begin nz8[g] <= |v7[18*g +: 18]; lz8[g] <= f_lz(v7[18*g +: 18]); end
    z9 <= (nz8 == '0); sg9 <= sg8;
    v9 <= v8 << 144; lz9 <= lz8[0]; eu9 <= eu8 - 13'sd88;
    for (int g = 1; g < 9; g++) if (nz8[g]) begin v9 <= v8 << (18 * (8 - g)); lz9 <= lz8[g]; eu9 <= eu8 + 13'sd56 - 13'(18 * (8 - g)); end
  end
  // ---- s10: 残りを寄せて、53bit と丸めの2bit に / s11: 丸める (桁上げは指数へ)
  logic [52:0] m10;
  logic        g10, t10, z11, sn11, si11, ss11;
  logic [64:0] rd;
  logic [17:0] tm;
  wire logic [161:0] nv = v9 << lz9;
  always_comb for (int i = 0; i < 18; i++) tm[i] = (5'(17 - i) >= lz9);          // ずらしても残りに入る桁
  always_ff @(posedge clk) begin
    m10 <= nv[161:109]; g10 <= nv[108]; t10 <= (|v9[89:0]) | (|(v9[107:90] & tm));
    e10 <= eu9 - $signed({8'd0, lz9});
    {sg10, z10} <= {sg9, z9};
    rd  <= {e10, m10[51:0]} + 65'(g10 & (t10 | m10[0]));
    z11 <= z10; sg11 <= (z10 & zs10) ? 1'b0 : sg10;
    {sn11, si11, ss11} <= {spn[10], spi[10], sps[10]};
  end
  logic zs7, zs8, zs9, zs10;                                                     // 引き算。答えが 0 なら +0
  always_ff @(posedge clk) {zs10, zs9, zs8, zs7} <= {zs9, zs8, zs7, sub6};
  wire logic lo = rd[64] | (rd[63:52] == '0), hi = ~rd[64] & (rd[63] | (&rd[62:52]));

  // ---- 整数へ: ずらした c の [161:98] が整数
  logic         fo2, fo3, fo4, fo5, fo6, fn2, fn3, fn4, fn5, fn6, fu6, fs6;
  logic [63:0]  i6, i7;
  // ---- 丸め: 小数点より下の桁を落とし、要れば1つ上へ
  logic [63:0]  r2, r3, r4, r5, ka3;
  logic [51:0]  kk;
  logic         rs2, rb2, ri3, rn2, rh2, rl2, rs3;
  logic [1:0]   md2;
  wire logic [5:0] sf = 6'(11'd1075 - ea);
  logic         hf2, od2, lw2;                                                   // すぐ下の桁 / 残す一番下の桁 / それより下
  logic [63:0]  o8, o9, o10, o11;
  logic [5:2]   vr;
  logic [6:2]   vi;
  logic [11:2]  vm;
  always_ff @(posedge clk) begin
    vi <= {vi[5:2], vv[1] & s_f2i}; vr <= {vr[4:2], vv[1] & s_rnd}; vm <= {vm[10:2], vv[1] & (s_mac | s_i2f)};
    fo2 <= s_un ? (ec >= 11'd1087) : (ec >= 11'd1086); fn2 <= fc & nc;
    {fo6, fo5, fo4, fo3} <= {fo5, fo4, fo3, fo2}; {fn6, fn5, fn4, fn3} <= {fn5, fn4, fn3, fn2};
    fu6 <= un5; fs6 <= cs5; i6 <= cw5[161:98] ^ {64{cs5}};
    i7 <= {64{vi[6]}} & ((fn6 | (fu6 & fs6)) ? 64'd0 : fo6 ? {fu6 | fs6, {63{~fs6}}} : i6 + 64'(fs6));
    r2  <= (fa & na) ? {13'h0fff, 51'd0} : za ? {ra[63], 63'd0} : ra;
    rs2 <= (ea < 11'd1023); rb2 <= (ea >= 11'd1075); md2 <= s_md;
    rh2 <= (ea == 11'd1022); rn2 <= na; rl2 <= ~za;
    for (int i = 0; i < 52; i++) kk[i] <= (6'(i) < sf);
    rs3 <= rs2;
    if (rs2) begin
      r3  <= {r2[63], 63'd0};
      ri3 <= 1'b0;
      ka3 <= {64{(md2 == 2'd0) ? (rh2 & rn2) : (md2 == 2'd2) ? (rl2 & r2[63]) : (md2 == 2'd3) & rl2 & ~r2[63]}} & {12'h3ff, 52'd0};
    end else begin
      r3  <= rb2 ? r2 : {r2[63:52], r2[51:0] & ~kk};
      ka3 <= {11'd0, 53'(kk) + 53'd1} & {64{~rb2}};
      ri3 <= (md2 == 2'd0) ? hf2 & (od2 | lw2) : (hf2 | lw2) & ((md2 == 2'd2) ? r2[63] : (md2 == 2'd3) & ~r2[63]);
    end
    r4  <= r3 + (ka3 & {64{ri3 | rs3}});
    r5  <= r4 & {64{vr[4]}};
    o8 <= i7; o9 <= o8 | r8; o10 <= o9; o11 <= o10;
  end
  always_comb begin
    hf2 = |(r2[51:0] & kk & ~(kk >> 1));
    od2 = (&kk) | (|(r2[51:0] & {kk[50:0], 1'b1} & ~kk));
    lw2 = |(r2[51:0] & (kk >> 1));
  end
  logic [63:0] r6, r7, r8;
  always_ff @(posedge clk) begin r6 <= r5; r7 <= r6; r8 <= r7; end
  assign y = ~vm[11] ? o11
           : sn11 ? (si11 ? {ss11, 11'h7ff, 52'd0} : {13'h0fff, 51'd0})
           : (z11 | lo) ? {sg11, 63'd0} : hi ? {sg11, 11'h7ff, 52'd0} : {sg11, rd[62:0]};
endmodule

module fpu64 (
  input  wire logic         clk, rst,
  input  wire logic         v_l, v_s,       // 長い道 / 短い道の命令 (取り消されなかったもの)
  input  wire logic [7:0]   f,              // 24 fwiden と 25 fnarrow は長い道
  input  wire logic [127:0] a, b, c,
  output logic      [127:0] o,              // 長い道 (s11 から組み合わせ)。呼ぶ側が q に OR して、結果まで 13
  output logic      [127:0] os              // 短い道 (s2)。同じく結果まで 4
);
  logic [127:0] y, s2, w3, w4;
  logic [1:0]   vw;
  logic [127:0] ra;
  wire logic    cv = v_l & f[5] & f[2];
  for (genvar k = 0; k < 2; k++) begin : g_l
    fd_lane u (.clk, .v(v_l & ~cv), .f, .a(a[64*k +: 64]), .b(b[64*k +: 64]), .c(c[64*k +: 64]), .y(y[64*k +: 64]));
    // 短い道 (fpu.sv と同じ形で、32bit ずつ比べる)
    logic [63:0] sa, sb, r2;
    logic        gh, eh, gl, el, za, zb, xa, xb, ma, mb, v1;
    logic [4:0]  g;
    wire logic na = xa & ma, nb = xb & mb;
    wire logic gu = gh | (eh & gl), eq = eh & el;
    wire logic e_ = ~na & ~nb & (eq | (za & zb));
    wire logic g_ = ~na & ~nb & ~(za & zb) & ((sa[63] ^ sb[63]) ? sb[63] : sa[63] ? ~gu & ~eq : gu);
    wire logic tb = na | (~nb & (g[2] ? ~e_ & ~g_ : g_));
    wire logic [63:0] mm = (na & nb) ? {13'h0fff, 51'd0} : tb ? {sb[63], sb[62:0] & {63{~zb}}} : {sa[63], sa[62:0] & {63{~za}}};
    always_ff @(posedge clk) begin
      v1 <= v_s & ~rst;
      g  <= f[4:0];
      sa <= a[64*k +: 64]; sb <= b[64*k +: 64];
      gh <= a[64*k+32 +: 32] > b[64*k+32 +: 32]; eh <= a[64*k+32 +: 32] == b[64*k+32 +: 32];
      gl <= a[64*k +: 32] > b[64*k +: 32];       el <= a[64*k +: 32] == b[64*k +: 32];
      za <= ~|a[64*k+52 +: 11]; zb <= ~|b[64*k+52 +: 11]; xa <= &a[64*k+52 +: 11]; xb <= &b[64*k+52 +: 11];
      ma <= |a[64*k +: 52]; mb <= |b[64*k +: 52];
      r2 <= {64{v1}} & (~g[4] ? {g[0] ? 1'b0 : ~sa[63], sa[62:0]} : (g[2] | (g[1:0] == 2'd3)) ? mm
          : {64{(g[1:0] == 2'd0) ? e_ : (g[1:0] == 2'd1) ? g_ : (e_ | g_)}});
    end
    assign s2[64*k +: 64] = r2;
    // f32 との変換。広げる: 下の f32 2つから / 狭める: 答えは下の 64bit に詰める
    logic [31:0] n3;
    logic [35:0] nr;
    logic        nn, ni, nz, nl;
    wire logic [31:0] wa = ra[32*k +: 32];
    wire logic [63:0] da = ra[64*k +: 64];
    always_ff @(posedge clk) begin
      w3[64*k +: 64] <= ~vw[0] ? 64'd0 : ~|wa[30:23] ? {wa[31], 63'd0} : (&wa[30:23]) ? ((|wa[22:0]) ? {13'h0fff, 51'd0} : {wa[31], 11'h7ff, 52'd0})
                      : {wa[31], 11'(wa[30:23]) + 11'd896, wa[22:0], 29'd0};
      nr <= {1'b0, {1'b0, da[62:52]} - 12'd896, da[51:29]} + 36'(da[28] & ((|da[27:0]) | da[29]));
      nn <= (&da[62:52]) & (|da[51:0]); ni <= &da[62:52]; nz <= ~vw[1]; nl <= da[63];
    end
    assign n3 = nz ? 32'd0 : nn ? 32'h7fc0_0000 : ni ? {nl, 31'h7f80_0000} : (nr[34] | (nr[33:23] == '0)) ? {nl, 31'd0} : (nr[33:23] >= 11'd255) ? {nl, 31'h7f80_0000} : {nl, nr[30:0]};
    always_ff @(posedge clk) w4[64*k +: 64] <= w3[64*k +: 64] | ((k == 0) ? {g_l[1].n3, g_l[0].n3} : 64'd0);
  end
  logic [127:0] w [4:11];
  logic [11:1]  vv;
  always_ff @(posedge clk) begin
    ra <= a; vw <= {cv & f[0], cv & ~f[0]};
    w[4] <= w4; for (int i = 5; i < 12; i++) w[i] <= w[i-1];
    vv <= rst ? '0 : {vv[10:1], v_l & ~cv};
  end
  assign o  = (y & {128{vv[11]}}) | w[11];
  assign os = s2;
endmodule
`default_nettype wire
