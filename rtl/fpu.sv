// fpu.sv -- f32 x 4 の小数。正解は emu/fp.h (docs/isa.md の癖のとおり: とても小さい数は 0、NaN は1種類、旗なし)
//   長い道 (結果まで 10): 足す 引く 掛ける 積和、整数との変換、丸め、おおよその値。毎サイクル出せる
//   短い道 (結果まで 4): 符号、比べる、最小最大。どちらも q に出る (使わないサイクルは 0)。同じサイクルに重ならないようにするのは、呼ぶ側
// 段の番号 s1.. は、入力のサイクルを 0 としたレジスタの段
`default_nettype none
// 積和の1本。a * b + c を1回だけ丸める。窓 75bit: 積は [48:1]、[0] は「下に何かある」の印、c は [74:51] から右へずらす
module fp_lane import ftab_pkg::*; (
  input  wire logic        clk, v,          // v: 長い道の命令が来た
  input  wire logic        alive,           // s7 の命令が生きている (リセットで消える)。次のサイクルの y に使う
  input  wire logic [7:0]  f,               // 命令の番号
  input  wire logic [31:0] a, b, c,
  output logic      [31:0] y                // s8 から組み合わせ
);
  // ---- s1: ほどく。足し算は a * 1 + b
  logic [8:1]  vv;
  logic [23:0] ma, mb, mc;
  logic [7:0]  ea, eb, ec;
  logic        ps, cs, na, nb, nc;          // 積と c の符号 / 仮数が 0 でない
  logic        s_i2f, s_f2i, s_un, s_mac, s_rnd, s_est;
  logic [1:0]  s_md;
  logic [31:0] ra;
  wire logic   add = (f[7:0] == 8'h01) | (f[7:0] == 8'h02);
  wire logic   mul = (f[7:0] == 8'h03);
  wire logic [31:0] b_ = add ? 32'h3f80_0000 : b;
  wire logic [31:0] c_ = f[5] ? a : add ? {b[31] ^ f[1], b[30:0]} : mul ? {a[31] ^ b[31], 31'd0} : {c[31] ^ (f[1] & f[2]), c[30:0]};
  always_ff @(posedge clk) begin
    ra <= a;
    ma <= {|a[30:23], a[22:0]}; mb <= {|b_[30:23], b_[22:0]}; mc <= {|c_[30:23], c_[22:0]};
    ea <= a[30:23]; eb <= b_[30:23]; ec <= c_[30:23];
    ps <= a[31] ^ b_[31] ^ (f[2] & f[0]);   // fnma (5) は積の符号を返す
    cs <= c_[31];
    na <= |a[22:0]; nb <= |b_[22:0]; nc <= |c_[22:0];
    s_mac <= ~f[5] & ~f[4];
    s_i2f <= f[5] & ~f[4] & ~f[3] & ~f[1];
    s_f2i <= f[5] & ~f[4] & ~f[3] & f[1];
    s_rnd <= f[5] & ~f[4] & f[3];
    s_est <= f[5] & f[4];
    s_un  <= f[0];
    s_md  <= f[1:0];
    vv <= {vv[7:1], v};
  end
  wire logic za = ~ma[23], zb = ~mb[23], zc = ~mc[23], fa = &ea, fb = &eb, fc = &ec;

  // ---- s2..s4: 掛け算 (17bit ごとの2つ) と、c をずらす量
  (* use_dsp = "yes" *) logic [40:0] m0;
  (* use_dsp = "yes" *) logic [30:0] m1;
  logic [40:0] p0;
  logic [30:0] p1;
  logic [47:0] pr;
  logic signed [10:0] ep2, ec2, d2, eu3, eu4;
  logic [6:0]  sh3;
  logic [23:0] mc2, mc3;
  logic        sub2, sub3, sub4, sub5, ps2, ps3, ps4, ps5, cs2, cs3, cs4, cs5;
  logic        i2f2, i2f3, f2i2, f2i3, pz2, pz3;
  logic [31:0] ra2, ra3;
  logic        st4, i2f4;
  logic        un2, un3;
  logic [74:0] cw4;                          // ずらした c
  logic [75:0] c4, x5, y5;                   // 整数から: 符号を広げて置く
  logic [1:0]  spn2, spn3, spn4, spn5, spn6, spn7;   // 特別な答え {ある, 無限大か}
  logic        sps2, sps3, sps4, sps5, sps6, sps7;
  wire logic   pinf = fa | fb;
  wire logic   nan  = (fa & na) | (fb & nb) | (fc & nc) | (fa & ~na & zb) | (fb & ~nb & za) | (pinf & fc & (ps ^ cs));
  wire logic signed [10:0] dd = ep2 + 11'sd27 - ec2;
  always_ff @(posedge clk) begin
    m0  <= ma * mb[16:0];
    m1  <= ma * mb[23:17];
    ep2 <= s_f2i ? 11'sd131 : s_i2f ? 11'sd173 : (za | zb) ? -11'sd400 : $signed({3'd0, ea}) + $signed({3'd0, eb}) - 11'sd127;   // 下駄つき。整数へ: 4 + 127 / 整数から: 46 + 127
    ec2 <= s_i2f ? 11'sd0 : $signed({3'd0, ec});
    mc2 <= {24{mc[23]}} & mc;
    {ps2, cs2} <= s_i2f ? 2'b10 : {ps, cs};
    sub2 <= s_i2f | (ps ^ cs);
    {i2f2, f2i2, un2} <= {s_i2f, s_f2i, s_un};
    ra2 <= ra;
    pz2 <= s_i2f | za | zb;                 // 積は 0
    spn2 <= (s_mac & (nan | pinf | fc)) ? {1'b1, ~nan} : 2'b00;
    sps2 <= pinf ? ps : cs;
    // s3
    p0  <= m0; p1 <= m1;
    eu3 <= dd[10] ? ec2 - 11'sd27 : ep2;
    sh3 <= dd[10] ? 7'd0 : (dd > 11'sd76) ? 7'd76 : dd[6:0];
    mc3 <= mc2;
    {sub3, ps3, cs3, i2f3, f2i3, un3, spn3, sps3} <= {sub2, ps2, cs2, i2f2, f2i2, un2, spn2, sps2};
    ra3 <= ra2; pz3 <= pz2;
    // s4
    pr  <= pz3 ? 48'd0 : 48'(p0) + {p1, 17'd0};
    cw4 <= {mc3, 51'd0} >> sh3;
    c4  <= {76{i2f3}} & {{43{ra3[31] & ~un3}}, ra3, 1'b0};
    st4 <= 1'b0;
    for (int i = 0; i < 24; i++) if (mc3[i] & (7'(i) + 7'd50 < sh3)) st4 <= 1'b1;
    eu4 <= eu3;
    {sub4, ps4, cs4, i2f4, spn4, sps4} <= {sub3, ps3, cs3, i2f3, spn3, sps3};
  end
  wire logic [75:0] cc = i2f4 ? c4 : {1'b0, cw4[74:1], cw4[0] | st4};
  wire logic [75:0] pp = {27'd0, pr, 1'b0};
  // ---- s5: 足す、または両方の向きに引く / s6: 正の方を選び、上から続く 0 を 15bit ごとに数える
  logic signed [10:0] eu5, eu6, eu7, e8;
  logic [74:0] v6, v7;
  logic [4:0]  nz6;
  logic [4:0][3:0] lz6;
  logic [3:0]  lz7;
  logic        sg6, sg7, z7;
  wire logic   ng = sub5 & x5[75];
  wire logic [74:0] sel = ng ? y5[74:0] : x5[74:0];
  function automatic logic [3:0] f_lz(logic [14:0] t);
    f_lz = 4'd15;
    for (int i = 0; i < 15; i++) if (t[i]) f_lz = 4'(14 - i);
  endfunction
  always_ff @(posedge clk) begin
    x5 <= sub4 ? pp - cc : pp + cc;
    y5 <= cc - pp;
    {sub5, ps5, cs5, eu5, spn5, sps5} <= {sub4, ps4, cs4, eu4, spn4, sps4};
    v6 <= sel;
    for (int g = 0; g < 5; g++) begin
      nz6[g] <= |sel[15*g +: 15];
      lz6[g] <= f_lz(sel[15*g +: 15]);
    end
    sg6 <= (sub5 & (x5 == '0)) ? 1'b0 : ng ? cs5 : ps5;
    {eu6, spn6, sps6} <= {eu5, spn5, sps5};
  end
  // ---- s7: 15bit 単位で寄せる / s8: 残りを寄せて、24bit と丸めの2bit に / 出口で丸める
  logic [23:0] m8;
  logic        g8, t8;
  wire logic [74:0] nv = v7 << lz7;
  always_ff @(posedge clk) begin
    {sg7, spn7, sps7} <= {sg6, spn6, sps6};
    z7  <= (nz6 == '0);
    if (nz6[4])      begin v7 <= v6;                 lz7 <= lz6[4]; eu7 <= eu6 + 11'sd27; end
    else if (nz6[3]) begin v7 <= {v6[59:0], 15'd0};  lz7 <= lz6[3]; eu7 <= eu6 + 11'sd12; end
    else if (nz6[2]) begin v7 <= {v6[44:0], 30'd0};  lz7 <= lz6[2]; eu7 <= eu6 - 11'sd3;  end
    else if (nz6[1]) begin v7 <= {v6[29:0], 45'd0};  lz7 <= lz6[1]; eu7 <= eu6 - 11'sd18; end
    else             begin v7 <= {v6[14:0], 60'd0};  lz7 <= lz6[0]; eu7 <= eu6 - 11'sd33; end
    m8 <= nv[74:51]; g8 <= nv[50]; t8 <= |nv[49:0];
    e8 <= en;
  end
  logic        mv2, mv3, rs3, mc7;
  logic [7:4]  mc_v;                         // 積和の道の答えを使う
  wire logic [31:0] rd = {e8[8:0], m8[22:0]} + 32'(g8 & (t8 | m8[0]));      // 桁上げは指数へ
  // 大きすぎ、小さすぎの判定は、足し算を待たない: 指数は s8 と同時に見ておき、桁上げが指数へ届くのは仮数が全部 1 のときだけ
  // (一番大きい数から桁上げすると、rd がそのまま無限大の形になる)
  wire logic signed [10:0] en = eu7 - $signed({7'd0, lz7});
  logic        eo8, em8, en8;                // 指数が 0 / 255 以上 / 負
  logic        ok8, in8, na8, sn8;           // 積和の答えを使う (特別でない) / 無限大 / NaN / 特別な答えの符号
  wire logic   cy = g8 & (&m8[22:0]);
  wire logic   lo = en8 | (eo8 & ~cy), hi = em8;
  wire logic   use_ = ok8 & ~lo & ~hi, inf_ = in8 | (ok8 & ~lo & hi);

  // ---- 整数へ: ずらした c の [74:43] が整数。s5 で符号を付ける
  logic [31:0] i5;
  logic        fi4, fu4, fs4, fo4, fn4;
  logic        fo3, fn3, fo2, fn2;
  // ---- 丸め: 小数点より下の桁を落とし、要れば1つ上へ
  logic [31:0] r2, r3, r4, r5;
  logic [22:0] k2;                           // 残す桁の下の 1 の並び
  logic        rs2, rb2, ri3, rn2, rh2, rl2; // 1より小さい / 大きいので、そのまま / 足す
  logic [1:0]  md2;
  logic [31:0] ka3;
  wire logic [4:0] sf = 5'(8'd150 - ea);     // 小数の桁数 1..23
  // ---- おおよその値。区間を選ぶ / 表 / 掛ける / 引く / 並べる
  logic [7:0]  t2;
  logic [33:0] t3;
  logic [9:0]  l2, l3;
  logic signed [9:0] x2, x3, x4, x5e;
  (* use_dsp = "yes" *) logic [23:0] q4;
  logic [19:0] c0, w5;
  logic [1:0]  es2, es3, es4, es5;           // 特別 0:ない 1:無限大 2:0 3:NaN
  logic        eg2, eg3, eg4, eg5;
  wire logic signed [9:0] xn = w5[19] ? x5e : x5e - 10'sd1;
  logic [31:0] e6, o6, o7, o8;               // 積和でない道の答え
  logic [5:2]  vr, ve;
  logic [5:2]  vi;
  always_ff @(posedge clk) begin
    vi <= {vi[4:2], vv[1] & s_f2i}; vr <= {vr[4:2], vv[1] & s_rnd}; ve <= {ve[4:2], vv[1] & s_est};
    mc_v <= {mc_v[6:4], mv3};
    en8 <= en[10]; eo8 <= (en == 11'sd0); em8 <= ~en[10] & (en[9:0] >= 10'd255);
    ok8 <= mc7 & ~spn7[1] & ~z7; in8 <= mc7 & (spn7 == 2'b11); na8 <= mc7 & (spn7 == 2'b10); sn8 <= mc7 & (spn7[1] ? spn7[0] & sps7 : sg7);
    mv2 <= vv[1] & (s_mac | s_i2f); mv3 <= mv2;
    // 整数へ
    fo2 <= s_un ? (ec >= 8'd159) : (ec >= 8'd158); fn2 <= fc & nc;
    {fo3, fn3} <= {fo2, fn2};
    {fu4, fs4, fo4, fn4} <= {un3, cs3, fo3, fn3};
    i5 <= {32{vi[4]}} & ((fn4 | (fu4 & fs4)) ? 32'd0 : fo4 ? {fu4 | fs4, {31{~fs4}}} : (cw4[74:43] ^ {32{fs4}}) + 32'(fs4));
    // 丸め
    r2  <= (fa & na) ? 32'h7fc0_0000 : za ? {ra[31], 31'd0} : ra;
    rs2 <= (ea < 8'd127); rb2 <= (ea >= 8'd150); md2 <= s_md;
    rh2 <= (ea == 8'd126); rn2 <= na; rl2 <= ~za;
    for (int i = 0; i < 23; i++) k2[i] <= (5'(i) < sf);
    // 1より小さい: 0 か 1
    if (rs2) begin
      r3  <= {r2[31], 31'd0};
      ri3 <= 1'b0;
      ka3 <= {32{(md2 == 2'd0) ? (rh2 & rn2) : (md2 == 2'd2) ? (rl2 & r2[31]) : (md2 == 2'd3) & rl2 & ~r2[31]}} & 32'h3f80_0000;
    end else begin
      r3  <= rb2 ? r2 : {r2[31:23], r2[22:0] & ~k2};
      ka3 <= {8'd0, 24'(k2) + 24'd1} & {32{~rb2}};
      ri3 <= (md2 == 2'd0) ? (|(r2[22:0] & k2 & ~(k2 >> 1))) & ((|(r2[22:0] & (k2 >> 1))) | ((k2 == '1) | (|(r2[22:0] & {k2[21:0], 1'b1} & ~k2))))
           : (|(r2[22:0] & k2)) & ((md2 == 2'd2) ? r2[31] : (md2 == 2'd3) & ~r2[31]);
    end
    rs3 <= rs2;
    r4  <= r3 + (ka3 & {32{ri3 | rs3}});
    r5  <= r4 & {32{vr[4]}};
    // おおよその値
    t2  <= {s_un, s_un ? {~ea[0], ra[22:17]} : ra[22:16]};
    l2  <= s_un ? ra[16:7] : ra[15:6];
    x2  <= s_un ? 10'sd190 - $signed({2'b00, 8'((9'(ea) + 9'd1) >> 1)}) : 10'sd253 - $signed({2'b00, ea});
    es2 <= (fa & na) ? 2'd3 : za ? 2'd1 : (s_un & ra[31]) ? 2'd3 : fa ? 2'd2 : 2'd0;
    eg2 <= ra[31];
    t3  <= f_tab(t2); l3 <= l2;
    {x3, es3, eg3} <= {x2, es2, eg2};
    q4  <= t3[13:0] * l3; c0 <= t3[33:14];
    {x4, es4, eg4} <= {x3, es3, eg3};
    w5  <= c0 - 20'(q4[23:10]);
    {x5e, es5, eg5} <= {x4, es4, eg4};
    e6  <= ~ve[5] ? 32'd0 : (es5 == 2'd3) ? 32'h7fc0_0000 : (es5 == 2'd1) ? {eg5, 31'h7f80_0000} : ((es5 == 2'd2) | (xn <= 0)) ? {eg5, 31'd0}
         : {eg5, xn[7:0], w5[19] ? w5[18:0] : {w5[17:0], 1'b0}, 4'd0};
    o6 <= i5 | r5; o7 <= o6 | e6; o8 <= o7 & {32{alive}};
  end
  assign mc7 = mc_v[7] & alive;
  assign y = o8 | {sn8, ({8{use_}} & rd[30:23]) | {8{inf_ | na8}}, ({23{use_}} & rd[22:0]) | {na8, 22'd0}};       // どれも、当たらなければ 0
endmodule

// 割り算と平方根。1サイクルに1ビット。既定は f32、E=11 M=52 で f64。約束は int_core の divider と同じ (soon が立って7サイクル後には y が読める。次の start まで保つ)
module fp_div #(parameter int E = 8, M = 23) (
  input  wire logic           clk, rst, start, sq,
  input  wire logic [E+M:0]   a, b,
  output logic                soon, done,
  output logic      [E+M:0]   y
);
  localparam logic [E+M-1:0] INF = {{E{1'b1}}, {M{1'b0}}};
  localparam logic [E+M:0]   QNAN = {1'b0, {(E+1){1'b1}}, {(M-1){1'b0}}};
  localparam int BIAS = (1 << (E - 1)) - 1;
  logic        s1, run, pre, post, q_, sg, st;   // 数える / 余りが 0 かを見る / 丸める
  logic [E+M:0] ra, rb;
  logic [$clog2(M+3)-1:0] n;
  logic [M+5:0] r;                           // 割り算: 比べる数 (割る数の2倍より小さい) / 平方根: 余り
  logic [M+1:0] q;                           // 答え: 一の位 (必ず 1)、小数部、丸め用の 1bit。その下は余りで分かる
  logic [M:0]   d;
  logic [M+2:0] x;                           // 平方根: 残りの桁を上から2つずつ
  logic signed [E+1:0] e;
  logic [1:0]  sp;                           // 特別 1:無限大 2:0 3:NaN
  wire logic [E-1:0] xa = ra[E+M-1:M], xb = rb[E+M-1:M];
  wire logic na = (&xa) & (|ra[M-1:0]), nb = (&xb) & (|rb[M-1:0]), ia = (&xa) & ~na, ib = (&xb) & ~nb;
  wire logic za = ~|xa, zb = ~|xb;
  wire logic lt = ra[M-1:0] < rb[M-1:0];
  wire logic od = ~ra[M];                    // 指数 (下駄なし) が奇数
  wire logic [M+5:0] t  = q_ ? {r[M+3:0], x[M+2:M+1]} : r;
  wire logic [M+6:0] df = {1'b0, t} - (q_ ? {3'b000, q, 2'b01} : {6'd0, d});
  logic [E+M-1:0] r0, r1;                    // 切り捨てた答えと、切り上げた答え。丸める前のサイクル (pre) に作っておく
  // 大きすぎ、小さすぎの判定は、丸めを待たない: 指数は初めから決まっていて、丸めの桁上げは届かない
  // (商は a >= b なら 2 - u 以下、a < b なら 2(b - u)/b < 2 - u。平方根は 2 - u/2 より小さい。u は答えの最後の1桁。どれも 2 には丸まらない)
  logic        lo, hi;
  wire logic   up = q[0] & (st | q[1]);
  wire logic   use_ = (sp == 2'd0) & ~lo & ~hi, inf_ = (sp == 2'd1) | ((sp == 2'd0) & ~lo & hi);
  // 次の余り。引けたか (df の一番上) は遅いので、最後の1回だけ選ぶ。数え終わった後の r は使わないので、止めなくてよい
  wire logic [M+5:0] ri  = q_ ? '0 : lt ? {4'd0, 1'b1, ra[M-1:0], 1'b0} : {5'd0, 1'b1, ra[M-1:0]};           // 小さければ倍にしておく
  wire logic [M+5:0] rn0 = s1 ? ri : q_ ? t : {t[M+4:0], 1'b0}, rn1 = s1 ? ri : q_ ? df[M+5:0] : {df[M+4:0], 1'b0};
  always_ff @(posedge clk) begin
    s1 <= start & ~rst;
    r  <= df[M+6] ? rn0 : rn1;
    if (start) {ra, rb, q_} <= {a, b, sq};
    if (s1) begin
      n  <= ($bits(n))'(M + 2);
      q  <= '0;
      d  <= {1'b1, rb[M-1:0]};
      sg <= q_ ? ra[E+M] : ra[E+M] ^ rb[E+M];
      x  <= od ? {1'b1, ra[M-1:0], 2'b00} : {2'b01, ra[M-1:0], 1'b0};
      e  <= q_ ? (E+2)'(((E+2)'(xa) + (E+2)'(BIAS) - (E+2)'(od)) >> 1)
               : (E+2)'(xa) - (E+2)'(xb) + (E+2)'(BIAS) - (E+2)'(lt);
      sp <= q_ ? (na ? 2'd3 : za ? 2'd2 : ra[E+M] ? 2'd3 : ia ? 2'd1 : 2'd0)
               : (na | nb | (ia & ib) | (za & zb)) ? 2'd3 : (ia | zb) ? 2'd1 : (ib | za) ? 2'd2 : 2'd0;
    end else if (run) begin
      q <= {q[M:0], ~df[M+6]};
      x <= {x[M:0], 2'b00};
      n <= n - 1'd1;
    end
    run  <= (s1 | (run & (n != 1))) & ~rst;
    pre  <= run & (n == 1) & ~rst;
    post <= pre & ~rst;
    st   <= (r != '0);
    r0   <= {e[E-1:0], q[M:1]};
    r1   <= {e[E-1:0], q[M:1]} + (E+M)'(1);
    lo   <= e[E+1] | (e == '0);
    hi   <= ~e[E+1] & (e[E:0] >= (E+1)'((1 << E) - 1));
    if (post) y <= (sp == 2'd3) ? QNAN : {sg, (({(E+M){use_}} & (up ? r1[E+M-1:0] : r0[E+M-1:0])) | ({(E+M){inf_}} & INF))};
  end
  assign soon = run & (n == 5);
  assign done = post;
endmodule

module fpu (
  input  wire logic         clk, rst,
  input  wire logic         v_l, v_s,       // 長い道 / 短い道の命令 (取り消されなかったもの)
  input  wire logic         v_ld, v_sd,     // 同じく f64 (fpu64.sv。長い道は結果まで 13)
  input  wire logic [7:0]   f,
  input  wire logic [127:0] a, b, c,
  output logic      [127:0] q
);
  logic [127:0] y, s2, dl, ds;
  logic [7:1] vv;
  fpu64 u_d (.clk, .rst, .v_l(v_ld), .v_s(v_sd), .f, .a, .b, .c, .o(dl), .os(ds));
  for (genvar k = 0; k < 4; k++) begin : g_l
    fp_lane u (.clk, .v(v_l), .alive(vv[7] & ~rst), .f, .a(a[32*k +: 32]), .b(b[32*k +: 32]), .c(c[32*k +: 32]), .y(y[32*k +: 32]));
    // 短い道。s1: ほどいて、上下半分ずつ比べる / s2: まとめる / q (s3)
    logic [31:0] ra, rb, r2;
    logic        gh, eh, gl, el, za, zb, xa, xb, ma, mb;
    logic [4:0]  g;
    logic        v1;
    wire logic na = xa & ma, nb = xb & mb;
    wire logic gu = gh | (eh & gl), eq = eh & el;                 // 符号も含めた、符号なしの大小
    wire logic e_ = ~na & ~nb & (eq | (za & zb));
    wire logic g_ = ~na & ~nb & ~(za & zb) & ((ra[31] ^ rb[31]) ? rb[31] : ra[31] ? ~gu & ~eq : gu);
    wire logic tb = na | (~nb & (g[2] ? ~e_ & ~g_ : g_));         // 最小最大で rb を選ぶ。13 最小、14 最大
    wire logic [31:0] mm = (na & nb) ? 32'h7fc0_0000 : tb ? {rb[31], rb[30:0] & {31{~zb}}} : {ra[31], ra[30:0] & {31{~za}}};
    always_ff @(posedge clk) begin
      v1 <= v_s & ~rst;
      g  <= f[4:0];
      ra <= a[32*k +: 32]; rb <= b[32*k +: 32];
      gh <= a[32*k+16 +: 16] > b[32*k+16 +: 16]; eh <= a[32*k+16 +: 16] == b[32*k+16 +: 16];
      gl <= a[32*k +: 16] > b[32*k +: 16];       el <= a[32*k +: 16] == b[32*k +: 16];
      za <= ~|a[32*k+23 +: 8]; zb <= ~|b[32*k+23 +: 8]; xa <= &a[32*k+23 +: 8]; xb <= &b[32*k+23 +: 8];
      ma <= |a[32*k +: 23]; mb <= |b[32*k +: 23];
      r2 <= {32{v1}} & (~g[4] ? {g[0] ? 1'b0 : ~ra[31], ra[30:0]} : (g[2] | (g[1:0] == 2'd3)) ? mm
          : {32{(g[1:0] == 2'd0) ? e_ : (g[1:0] == 2'd1) ? g_ : (e_ | g_)}});
    end
    assign s2[32*k +: 32] = r2;
  end
  always_ff @(posedge clk) begin
    vv <= rst ? '0 : {vv[6:1], v_l};
    q  <= y | s2 | dl | ds;                 // どれも、使わないサイクルは 0
  end
endmodule
`default_nettype wire
