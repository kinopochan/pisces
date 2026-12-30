// Pisces の CPU 本体 (仕様は docs/isa.md): 命令取り出し + 待ちの判定 + ALU + 一口命令 + シフト + 掛け算 + ロード/ストア + 分岐と呼び出し
//   IF0 -> IF1 -> ID -> RR -> EX -> WB
// 結果を使えるまで (サイクル): ALU 1 / 比較など 2 / シフト 2 + SREG / ほかの一口 3 / ロード 4 / 掛け算 6。どれも毎サイクル出せる
//   小数 (fpu.sv): 比べる 最小最大 符号 4 / 足す 掛ける 積和 変換 おおよその値 10 (f64 は 13)。どれも毎サイクル
//   割り算 幅 + 5、小数の割り算と平方根 31 (本線の外。1つずつ。結果を使わない命令は先へ進む)
// 分岐の成立、ジャンプ、呼び出し、戻りの損は 4
// 待ち: 結果待ち、同じrdへの書き込み、書き込み枠の衝突。判定は1サイクル前に済ませて、レジスタ stall で止める
// ストア: サイクル2でタグを見て、当たったら3で書く。後ろ3命令以内のロードへはバイトごとに転送する (止めない)
// キャッシュ: 命令とデータ 32KB ずつ、直接写像、1行64バイト。データは書き戻し
//   外れたと分かるのは EX の3サイクル後。結果を使う命令はまだ EX に来ていないので、次に EX へ来る1命令を取り消して取り直すだけでよい。
//   先に出た3命令までは、そのまま終わらせる。その中で外れたロードとストアは列に積み、補充の係 (後ろの方) が順にやり直す
//   ストアは命令キャッシュの同じ行を無効にする。書いた命令は、16命令以上あとか、fence.i のあとなら必ず新しい
// cas: いつも「外れた」ことにして、補充の係の列に積む。係が順に済ませる
//   cas の後の命令は、cas が済むまで出さない (同じ行に当たるストアが先に書かないように)。割り込みも、済むまで次の命令が出ないので間に入らない
//   メモリと VRAM の cas はキャッシュの中で / I/O の cas は x_* の口で (返事 x_ack まで待つ)。x_lock は読みの初めから、書き終わるまで
// 命令の形は docs/isa.md。命令の分類 (dec_pkg、isa/isa.py が作る) は、命令キャッシュに書くときに済ませて、語の横に4ビットで持つ
//   ONE 1サイクル / X 比較 sel shuf 2 / SH 桁ずらしと ext 2 / Y ほかの一口と端で止まる足し引き 3 / LD 4 / MUL 6 / FS 小数の短い道 4 / FP 長い道 10 / DIV 整数と小数の割り算
// 例外の番号 1:未実装命令 / 8+n:割り込み / 16+n:trap。同期例外は段を変えず、CTX[0] を1にする。リセットで CTX = 段7
// I/O (番地の [39] = 1) のロードは幅によらず 64bit をそのまま返す。ストアのすぐ後のロードは、先に届くことがある
// まだない: f64
`default_nettype none
// 64bitレーンのシフト。左用と右用を別に持ち、使わない方は 0。1段目で16単位、2段目で残りと、隣の要素から来たビットの始末
//   SREG=0: 入力の次のサイクルに y (結果まで2) / 1: さらに1段 (結果まで3)
module simd_shift #(parameter int SREG = 0) (
  input  wire logic        clk, en,         // en: 桁ずらしの命令。そうでなければ y は 0 (後で選ばずに OR できる)
  input  wire logic [63:0] a,
  input  wire logic [5:0]  n,
  input  wire logic [1:0]  ew,
  input  wire logic [1:0]  kind,            // 0:ext 1:shl 2:shr 3:sar
  input  wire logic [2:0]  xs,              // ext: {符号つき, 元の幅}
  output logic      [63:0] y
);
  wire logic [5:0]  m = n & {ew == 2'd3, ew >= 2'd2, ew >= 2'd1, 3'b111} & {6{kind != 2'd0}};
  logic [63:0] cr, cl, keep, o;             // 右用、左用 / 隣の要素から来たのではないビット
  logic [3:0]  fn;
  logic [7:0]  sg;                          // バイトごとの、埋めるビット
  always_ff @(posedge clk) begin
    cr   <= a >> {m[5:4], 4'd0};
    cl   <= a << {m[5:4], 4'd0};
    fn   <= m[3:0];
    for (int i = 0; i < 64; i++) keep[i] <= (kind == 2'd0) ? ((i & ((8 << ew) - 1)) < (8 << xs[1:0])) : (kind == 2'd1) ? (i & ((8 << ew) - 1)) >= int'(m)
                                                           : ((i & ((8 << ew) - 1)) + int'(m)) < (8 << ew);
    for (int b = 0; b < 8; b++) sg[b] <= (kind == 2'd0) ? xs[2] & a[8 * ((b & ~((1 << ew) - 1) & 7) | ((1 << xs[1:0]) - 1)) + 7]
                                                           : (kind == 2'd3) & a[8 * (b | ((1 << ew) - 1)) + 7];
    if (~en | kind == 2'd1) cr <= '0;
    if (~en | kind != 2'd1) cl <= '0;
    if (~en) sg <= '0;
  end
  wire logic [63:0] fr = cr >> fn, fl = cl << fn;
  always_comb for (int i = 0; i < 64; i++) o[i] = keep[i] ? fr[i] | fl[i] : sg[i/8];
  if (SREG != 0) begin : g_r
    always_ff @(posedge clk) y <= o;
  end else begin : g_c
    assign y = o;
  end
endmodule

// 64bitレーンの掛け算 (16x4、32x2、64x1)。16bitの桁どうしの積16個を、幅に応じて足す
//   入力 -> aq -> m -> p -> 32bitどうしの積 bk -> 最後の足し算 (sm, hm, h0, h1) -> y (結果まで6)
module simd_mul (
  input  wire logic        clk, en,         // en: 答えが次のサイクルに要る。そうでなければ y は 0
  input  wire logic [63:0] a, b,
  input  wire logic [1:0]  ew,
  input  wire logic        hi, sgn,
  output logic      [63:0] y
);
  logic signed [16:0] aq [0:3], bq [0:3];
  (* use_dsp = "yes" *) logic signed [33:0] m [0:3][0:3];
  logic signed [33:0] p [0:3][0:3];
  logic signed [66:0] bk [0:1][0:1];
  logic [31:0]  dg [0:3];                   // 16bitどうしの積
  logic [63:0]  sm;                         // 幅 16/32 の答えと、幅 64 の下半分
  logic [1:0]   w [1:4];
  logic         h [1:4], h64;
  // 幅 64 の最後の足し算: 3つを2つにまとめ、桁上げを80ビット目で切る。上は桁上げなし/ありの両方を作って後で選ぶ
  logic [127:0] m1, m2, bs, cx, cy;
  logic [48:0]  slo;                        // ビット 32..79 の和と桁上げ
  logic [15:0]  hm;                         // ビット 64..79
  logic [47:0]  h0, h1;                     // ビット 80..127
  logic         hc;
  always_comb begin
    bs  = {bk[1][1][63:0], bk[0][0][63:0]};
    m1  = 128'(bk[0][1]) <<< 32;
    m2  = 128'(bk[1][0]) <<< 32;
    cx  = bs ^ m1 ^ m2;
    cy  = {((bs & m1) | (bs & m2) | (m1 & m2)), 1'b0};
    slo = {1'b0, cx[79:32]} + {1'b0, cy[79:32]};
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++) begin       // 要素の一番上の桁だけ符号つき
      aq[i] <= {sgn & a[16*i+15] & ((ew <= 2'd1) | ((ew == 2'd2) & (i % 2 == 1)) | (i == 3)), a[16*i +: 16]};
      bq[i] <= {sgn & b[16*i+15] & ((ew <= 2'd1) | ((ew == 2'd2) & (i % 2 == 1)) | (i == 3)), b[16*i +: 16]};
    end
    for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) begin
      m[i][j] <= aq[i] * bq[j];
      p[i][j] <= m[i][j];
    end
    for (int i = 0; i < 2; i++) for (int j = 0; j < 2; j++)
      bk[i][j] <= 67'(p[2*i][2*j]) + ((67'(p[2*i+1][2*j]) + 67'(p[2*i][2*j+1])) <<< 16) + (67'(p[2*i+1][2*j+1]) <<< 32);
    for (int i = 0; i < 4; i++) dg[i] <= p[i][i][31:0];
    {hc, hm} <= slo[48:32];
    h0 <= cx[127:80] + cy[127:80];
    h1 <= cx[127:80] + cy[127:80] + 48'd1;
    for (int i = 0; i < 4; i++)
      sm[16*i +: 16] <= (w[4] == 2'd3) ? ((i < 2) ? bk[0][0][16*(i%2) +: 16] : slo[16*(i%2) +: 16])
                      : (w[4] == 2'd2) ? bk[i/2][i/2][(h[4] ? 32 : 0) + 16*(i%2) +: 16]
                                       : dg[i][(h[4] ? 16 : 0) +: 16];
    w[1] <= ew;
    h[1] <= hi;
    for (int i = 2; i <= 4; i++) w[i] <= w[i-1];
    for (int i = 2; i <= 4; i++) h[i] <= h[i-1];
    h64  <= (w[4] == 2'd3) & h[4];
    if (~en) begin sm <= '0; h64 <= 1'b0; end
  end
  assign y = h64 ? {hc ? h1 : h0, hm} : sm;
endmodule

// 逐次の割り算器。1サイクルに1ビット。start のサイクルを0として、幅 w のとき w+3 から y が有効 (次の start の途中まで保つ)
//   soon は w-4 のサイクルに1回立つ (結果を選ぶのは w+4)。速い回路に差し替えるときも、この約束だけ守ればよい
module divider (
  input  wire logic        clk, rst, start,
  input  wire logic [63:0] a, b,
  input  wire logic [1:0]  ew,
  input  wire logic [1:0]  f,               // 0:divu 1:divs 2:remu 3:rems
  output logic             soon, done,
  output logic      [63:0] y
);
  logic        s1, run, post;
  logic [63:0] ra, rb;                      // 受け取ったまま
  logic [1:0]  w;
  logic        sgn, rem, nq, nr;
  logic [63:0] q, d;                        // q: 上から割られる数が出ていき、下から商が入る
  logic [63:0] r;
  logic [6:0]  cnt;
  // 見る幅だけ取り出して、符号なしの大きさにする
  logic        na, nb;
  logic [63:0] ma, xa, xb;
  always_comb begin
    unique case (w)
      2'd0:    begin ma = 64'hff;        na = ra[7];  nb = rb[7];  end
      2'd1:    begin ma = 64'hffff;      na = ra[15]; nb = rb[15]; end
      2'd2:    begin ma = 64'hffff_ffff; na = ra[31]; nb = rb[31]; end
      default: begin ma = '1;            na = ra[63]; nb = rb[63]; end
    endcase
    na &= sgn;
    nb &= sgn;
    xa = ((ra ^ {64{na}}) + 64'(na)) & ma;
    xb = ((rb ^ {64{nb}}) + 64'(nb)) & ma;
  end
  wire logic [64:0] t  = {r, q[63]};
  wire logic [64:0] df = t - {1'b0, d};     // r < d なので、t < 2d。借りが出なければ引ける
  always_ff @(posedge clk) begin
    s1 <= start & ~rst;
    if (start) begin
      {ra, rb, w} <= {a, b, ew};
      sgn <= f[0];
      rem <= f[1];
    end
    if (s1) begin
      unique case (w)                       // 上へ詰めておき、幅の回数だけ回す
        2'd0:    q <= {xa[7:0], 56'd0};
        2'd1:    q <= {xa[15:0], 48'd0};
        2'd2:    q <= {xa[31:0], 32'd0};
        default: q <= xa;
      endcase
      d   <= xb;
      r   <= '0;
      nq  <= (na ^ nb) & ((rb & ma) != '0);        // 0で割ったときは、全部1の商をそのまま出す
      nr  <= na;
      cnt <= 7'd8 << w;
    end else if (run) begin
      r   <= df[64] ? t[63:0] : df[63:0];
      q   <= {q[62:0], ~df[64]};
      cnt <= cnt - 7'd1;
    end
    run  <= (s1 | (run & (cnt != 7'd1))) & ~rst;
    post <= run & (cnt == 7'd1) & ~rst;
    if (post) y <= ((rem ? r : q) ^ {64{rem ? nr : nq}}) + 64'(rem ? nr : nq) & ma;
  end
  assign soon = run & (cnt == 7'd6);
  assign done = post;
endmodule

module int_core
  import alu_pkg::*;
  import dec_pkg::*;
#(parameter int SREG = 0)
(
  input  wire logic         clk, rst,
  input  wire logic [7:1]   i_irq,          // 割り込み要求 (受けられるまで立てておく)
  output logic              o_irq_ack,      // 受けた (o_irq_n の段)
  output logic      [2:0]   o_irq_n,
  input  wire logic         fi_we,          // 命令キャッシュへ (データとタグ)
  input  wire logic         fd_we,          // データキャッシュへ (同上、16バイト)
  input  wire logic [39:0]  f_addr,
  input  wire logic [127:0] f_data,
  output logic              o_valid, o_imiss, o_dmiss,
  output logic      [5:0]   o_rd,
  output logic      [127:0] o_data,
  output logic              io_we,          // I/O と VRAM への書き込み: 番地の [39] が1のストア。待ちなし
  output logic      [39:0]  io_addr,
  output logic      [15:0]  io_be,          // バイトの位置は番地の下4ビットどおり
  output logic      [127:0] io_data,
  output logic              io_re,          // I/O の読み出し。取り消されることはなく、1つのロードで必ず1回だけ立つ
  output logic      [39:0]  io_raddr,
  input  wire logic [63:0]  io_rdata,       // io_re の次のサイクルに返す
  output logic              m_valid,        // メモリへの要求。m_ready と同時に立ったら渡った
  input  wire logic         m_ready,
  output logic              m_we,           // 1: 16バイト書く / 0: 1行 (64バイト、番地の下6ビットは0) 読む
  output logic      [39:0]  m_addr,
  output logic      [127:0] m_wdata,
  input  wire logic         m_rvalid,       // 読んだ中身。16バイトずつ4回、番地の順。m_rpop で受け取る
  input  wire logic [127:0] m_rdata,
  output logic              m_rpop,
  output logic              x_req,          // I/O への cas。x_ack と同時に立ったら済んだ (読みなら、そのサイクルの x_rdata)
  output logic              x_we,
  output logic              x_lock,         // cas の最中: ほかの CPU の cas を間に入れないこと
  output logic      [39:0]  x_addr,
  output logic      [15:0]  x_be,
  output logic      [127:0] x_wdata,
  input  wire logic         x_ack,
  input  wire logic [127:0] x_rdata
);
  // 補充の係 (c_*) とリセット中の流し込み (f*) が使う、キャッシュの2つめの口
  logic         qi_we, qit_we, qit_v, qd_sel, qdt_we;
  logic [15:0]  qd_be;
  logic [39:0]  q_addr;
  logic [127:0] q_data;
  logic [3:0]   q_pre;
  logic         ci_we, cit_we, cd_sel, cdt_we;
  logic [15:0]  cd_be;
  logic [39:0]  c_addr;
  logic [127:0] c_data;
  always_ff @(posedge clk) begin
    qi_we  <= rst ? fi_we : ci_we;
    qd_sel <= rst ? fd_we : cd_sel;
    qd_be  <= rst ? {16{fd_we}} : cd_be;
    qdt_we <= rst ? fd_we : cdt_we;
    q_addr <= rst ? f_addr : c_addr;
    q_data <= rst ? f_data : c_data;
    q_pre  <= f_pre(rst ? f_data[31:0] : c_data[31:0]);
  end
  // 分岐の予測: 行き先と「曲がると見る」印を、命令キャッシュへ書くときに作っておく。取り出しの2段目で印が立っていたら、そのまま行き先を取りに行く
  //   曲がると見る: 後ろ向きの bz / bnz と、行き先の決まった j / call (fence は別)。行き先が 4MB の区切りをまたぐときは見ない (上の桁を計算しないため)
  //   損: 当たれば1、外れれば4。外れた命令の行からは、でたらめな印も出るが、その命令が実行の順番に来たところで取り直すので害はない
  function automatic logic [20:0] f_pred(logic [21:2] pc, logic [31:0] i);
    logic        br = (i[31:29] == 3'b011);
    logic [19:0] o  = br ? {i[25:20], i[13:0]} : i[19:0];
    logic [20:0] s  = {1'b0, pc} + {1'b0, o};
    return {(br ? i[25] : (i[31:27] == 5'b11110) & (i[26] | (i[25:20] == '0))) & (s[20] == o[19]), s[19:0]};
  endfunction
  logic [20:0]  q_prd;
  always_ff @(posedge clk) q_prd <= rst ? f_pred(f_addr[21:2], f_data[31:0]) : f_pred(c_addr[21:2], c_data[31:0]);
  // 命令キャッシュのタグの書き込み: 流し込み、補充の終わり、ストアによる無効化
  logic         sn_kill;
  logic [8:0]   sn_ix, qit_ix;
  logic [24:0]  qit_tag;
  always_ff @(posedge clk) begin
    qit_we  <= (rst & fi_we) | cit_we | sn_kill;
    qit_v   <= rst | cit_we;
    qit_ix  <= rst ? f_addr[14:6] : cit_we ? c_addr[14:6] : sn_ix;
    qit_tag <= rst ? f_addr[39:15] : c_addr[39:15];
  end

  // ======== 命令取り出し ========
  logic        redir, stall;                // どちらもレジスタ
  logic [37:0] redir_pc, pc1, pc2;
  logic        v1, v2, started;
  wire logic        en  = ~stall | redir;
  logic        redir_m;                     // 1: 外れたための取り直し (pcq へ) / 0: 分岐やジャンプ
  logic [37:0] pcq;
  logic        p1, p2, d_p;                 // 曲がると見た
  logic [19:0] ptg1, ptg2;
  wire logic [37:0] npc = redir ? (redir_m ? pcq : redir_pc) : p2 ? {pc2[37:20], ptg2} : started ? pc1 + 38'd1 : 38'd0;

  (* ram_style = "block" *) logic [35:0] imem [0:8191];      // {分類, 命令}
  (* ram_style = "block" *) logic [25:0] itag [0:511];
  (* ram_style = "block" *) logic [20:0] iprd [0:8191];      // {印, 行き先の [21:2]}
  logic [31:0] i1, i2;
  logic [3:0]  c1, c2;
  logic [25:0] it1, it2;
  initial for (int i = 0; i < 512; i++) itag[i] = '0;
  initial for (int i = 0; i < 8192; i++) iprd[i] = '0;
  initial for (int i = 0; i < 8192; i++) imem[i] = '0;   // BRAMの電源投入時の値。外れた命令の不定値が待ちの判定へ流れないように
  always_ff @(posedge clk) if (qi_we) imem[q_addr[14:2]] <= {q_pre, q_data[31:0]};
  always_ff @(posedge clk) if (qi_we) iprd[q_addr[14:2]] <= q_prd;
  always_ff @(posedge clk) if (qit_we) itag[qit_ix] <= {qit_v, qit_tag};
  always_ff @(posedge clk) if (en) begin
    {c1, i1} <= imem[npc[12:0]];
    {c2, i2} <= {c1, i1};
    it1 <= itag[npc[12:4]];
    it2 <= it1;
    {p1, ptg1} <= iprd[npc[12:0]];
    ptg2 <= ptg1;
    pc1 <= npc;
    pc2 <= pc1;
  end
  always_ff @(posedge clk) begin
    started <= ~rst;
    if (rst) {v1, v2} <= 2'b00;
    else if (en) begin
      v1 <= 1'b1;
      v2 <= v1 & ~redir & ~p2;
    end
    if (rst) p2 <= 1'b0;
    else if (en) p2 <= p1 & v1 & ~redir & ~p2;
    if (en) d_p <= p2;
  end
  wire logic miss2 = it2 != {1'b1, pc2[37:13]};

  logic        d_v, d_miss, d_und;
  logic [31:0] d_i;
  logic [3:0]  d_c;
  logic [37:0] d_pc;
  always_ff @(posedge clk) begin
    if (rst) d_v <= 1'b0;
    else if (en) d_v <= v2 & ~redir;
    if (en) {d_miss, d_i, d_c, d_pc, d_und} <= {miss2, i2, c2, pc2, c2 == C_UND};
  end

  // ======== RR: 解読、待ちの判定、レジスタ読み出し ========
  // 結果までのサイクルの種類 (1つだけ立つ。結果を書かない命令はどれも立たない)
  localparam int LSH = 2 + SREG;
  localparam int LW  = 10, LF = 13;         // 小数の長い道 f32 / f64
  typedef struct packed { logic one, x, y, sh, ld, mul, div, mi, fs, fp, fd; } kind_t;   // mi: やり直したロード
  function automatic kind_t f_kind(logic [3:0] c, logic [31:0] i);
    f_kind.mi  = 1'b0;
    f_kind.one = (c == C_ONE) | (c == C_CALL) | (c == C_MFS);
    f_kind.x   = (c == C_X);
    f_kind.y   = (c == C_Y);
    f_kind.sh  = (c == C_SH);
    f_kind.ld  = (c == C_LD);
    f_kind.mul = (c == C_MUL);
    f_kind.div = (c == C_DIV);
    f_kind.fs  = (c == C_FS);
    f_kind.fp  = (c == C_FP) & ~(i[26] | (i[5] & i[2]));
    f_kind.fd  = (c == C_FP) & (i[26] | (i[5] & i[2]));   // .d と fnarrow.w
  endfunction
  function automatic logic [LF:1] f_lat(kind_t k);   // 書き込み枠の位置
    f_lat = '0;
    f_lat[1] = k.one;
    f_lat[2] = k.x;
    f_lat[LSH] = f_lat[LSH] | k.sh;
    f_lat[3] = f_lat[3] | k.y;
    f_lat[4] = k.ld | k.fs;
    f_lat[6] = k.mul;
    f_lat[LW] = k.fp;
    f_lat[LF] = k.fd;
  endfunction
  function automatic logic f_userb(logic [31:0] i);   // 大分類 0 と 1 と 3
    return ~i[31] & ~i[30] & (~i[29] | i[28]);
  endfunction

  wire logic [3:0]  d_op  = d_i[31:28];
  wire kind_t       d_k   = f_kind(d_c, d_i);
  wire logic [LF:1] d_lat = f_lat(d_k);
  wire logic        d_br  = (d_c == C_BR);
  wire logic        d_jmp = (d_c == C_JMP) | (d_c == C_CALL);
  wire logic        d_ld  = (d_c == C_LD);
  wire logic        d_cas = (d_c == C_LD) & d_i[29];
  wire logic        d_st  = (d_c == C_ST);
  wire logic        d_mst = (d_c == C_ST) & ~d_i[30];
  wire logic        d_use_rb = f_userb(d_i);
  wire logic [5:0]  d_rd = d_i[25:20], d_ra = d_i[19:14], d_rb = d_i[13:8];
  // 即値: 幅に切って、全要素へ
  function automatic logic [63:0] f_rep(logic [19:0] v, logic [1:0] ew);
    unique case (ew)
      2'd0:    return {8{v[7:0]}};
      2'd1:    return {4{v[15:0]}};
      2'd2:    return {2{{12{v[19]}}, v}};
      default: return {{44{v[19]}}, v};
    endcase
  endfunction
  wire logic [63:0] imm64 = f_rep({{6{d_i[13]}}, d_i[13:0]}, d_i[27:26]);
  wire logic        d_li  = (d_op == 4'd13), d_lih = (d_op == 4'd14) & ~d_i[26], d_lpc = (d_op == 4'd14) & d_i[26];
  wire logic [63:0] cst   = (f_rep(d_i[19:0], d_i[27:26]) & {64{d_li}}) | ({{32{d_i[19]}}, d_i[19:0], 12'd0} & {64{d_lih}});
  wire logic [37:0] d_pc1 = d_pc + 38'd1;
  wire logic [37:0] d_rel = d_pc + {{18{d_br ? d_i[25] : d_i[19]}}, d_br ? d_i[25:20] : d_i[19:14], d_i[13:0]};

  // fence: 次の命令へ跳ぶだけ (取り直しの間に、前のストアが I/O に届く) / fence.i: さらに RR で8サイクル待ってから跳ぶ
  function automatic logic f_fi(logic [3:0] c, logic [31:0] i);
    return (c == C_JMP) & ~i[27] & i[21];
  endfunction
  logic [2:0] fcnt;
  logic       fdone;
  always_ff @(posedge clk) begin
    fcnt  <= (stall & ~redir & f_fi(d_c, d_i)) ? fcnt + 3'd1 : 3'd0;
    fdone <= (fcnt == 3'd6);
  end
  wire logic d_sys  = (d_c >= C_SYS);
  wire logic d_trap = (d_c == C_SYS) & d_i[0];
  wire logic d_rte  = (d_c == C_SYS) & d_i[1];
  wire logic d_mts  = (d_c == C_SYS) & d_i[2];
  wire logic d_mfs  = (d_c == C_MFS);
  // 割り込みは RR の命令の代わりに入る。その命令が待っていても受ける (割り算の結果待ちなどで遅れない)
  logic      irq_q, e_sys, w_sys;
  logic [2:0] irq_n;
  wire logic run    = d_v & ~redir & ~rst & ~d_miss;
  wire logic t_irq  = run & irq_q & ~e_sys & ~w_sys;     // CTX を書いた直後は、前の段での判定なので見送る
  wire logic t_syn  = run & ~t_irq & ~stall & (d_und | d_trap);
  wire logic go     = run & ~t_irq & ~stall & ~d_und;
  // 後で書かれる結果の列。添字 k = 今から何サイクル後に書き込み枠 (EXの結果の選択) へ来るか
  logic         ev [1:LF-1], efr [1:LF-1];        // 有効 / 今EXにいる (redir なら取り消す)
  logic [5:0]   erd [1:LF-1];
  kind_t        ek [1:LF-1];
  // 外の演算器の口 (整数の割り算器と、小数の割り算・平方根)。投げてから結果が列に入るまで、rd を u_rd に覚えておく
  //   u_pend: 結果待ち / u_busy: 次を受け取れない / u_fire: 次のサイクルに列の6番目へ入る (= 7サイクル後に結果を選ぶ)
  //   u_want: 列に入りたいが、小数の長い道の結果が6番目を通るので待っている (演算器の答えは、次を投げるまで残る)
  logic         u_pend, u_busy, u_new, u_fire, u_want, dv_soon, dv_done;
  logic [5:0]   u_rd;
  logic         mi_fire;                    // やり直したロードの値を列の2番目へ
  logic [5:0]   mi_rd;
  always_ff @(posedge clk) begin
    u_new  <= go & d_k.div;
    u_fire <= (dv_soon | u_want) & ~ev[8] & ~rst;
    u_want <= (dv_soon | u_want) & ev[8] & ~rst;
    if (go & d_k.div) u_rd <= d_rd;
    u_pend <= ((go & d_k.div) | (u_pend & ~u_fire & ~(u_new & redir))) & ~rst;
    u_busy <= ((go & d_k.div) | (u_busy & ~dv_done & ~(u_new & redir))) & ~rst;
    // 一番上: f64 の長い道の入り口 / 6番目: 上からのものと、外から入るもの (同時には来ない)
    ev[LF-1]  <= go & d_lat[LF] & ~rst;
    efr[LF-1] <= 1'b1;
    erd[LF-1] <= d_rd;
    ek[LF-1]  <= d_k;
    ev[6]  <= (u_fire | (ev[7] & ~(efr[7] & redir))) & ~rst;
    erd[6] <= u_fire ? u_rd : erd[7];
    ek[6]  <= u_fire ? '{div: 1'b1, default: 1'b0} : ek[7];
    efr[6] <= 1'b0;
  end
  always_ff @(posedge clk) for (int k = 1; k <= LF - 2; k++) if (k != 6) begin
    ev[k]  <= ((ev[k+1] & ~(efr[k+1] & redir)) | (go & d_lat[k+1])) & ~rst;
    efr[k] <= go & d_lat[k+1];
    erd[k] <= ev[k+1] ? erd[k+1] : d_rd;    // 枠の衝突は stall が防ぐので、両方が有効にはならない
    ek[k]  <= ev[k+1] ? ek[k+1]  : d_k;
    if (k == 2 & mi_fire) begin ev[2] <= ~rst; erd[2] <= mi_rd; ek[2] <= '{mi: 1'b1, default: 1'b0}; end   // 空いているのを見て出す (S_FIRE)
  end

  // 次のサイクルに RR にいる命令 c が待つべきか。相手は次のサイクルでの列 (= 今の k+1) と、今 RR から出る命令
  function automatic logic f_dep(logic [31:0] c, logic [5:0] rd);
    return (rd == c[19:14]) | (rd == c[25:20]) | (f_userb(c) & (rd == c[13:8]));
  endfunction
  logic       st_hold, st_new;
  logic [1:0] cwt;                          // cas を出してから、外れたと分かる (dmq) まで
  always_ff @(posedge clk) cwt <= rst ? 2'd0 : (go & d_cas) ? 2'd3 : cwt - 2'(cwt != 0);
  logic [LF:1] n_lat;
  kind_t      n_k;
  always_comb begin
    n_k     = f_kind(c2, i2);
    n_lat   = f_lat(n_k);
    st_hold = 1'b0;
    st_new  = 1'b0;
    for (int k = 1; k <= LF - 2; k++) begin
      st_hold |= ev[k+1] & (f_dep(d_i, erd[k+1]) | d_lat[k]);
      st_new  |= ev[k+1] & (f_dep(i2,  erd[k+1]) | n_lat[k]);
    end
    // 外の演算器: 結果待ちの rd、口がふさがっている、列の6番目との衝突
    st_hold |= (u_pend & f_dep(d_i, u_rd)) | ((u_busy | u_want) & d_k.div) | (u_fire & d_lat[6]);
    st_new  |= (u_pend & f_dep(i2,  u_rd)) | ((u_busy | u_want) & n_k.div) | (u_fire & n_lat[6]);
    st_hold |= f_fi(d_c, d_i) & ~fdone;
    st_new  |= f_fi(c2, i2);
    st_hold |= (cwt != 0);
    st_new  |= (cwt != 0) | (d_v & d_cas);
    st_new  |= d_v & d_k.div & n_k.div;
    st_new  |= d_v & d_sys & (c2 >= C_SYS);   // 特殊レジスタは1つ空けて使う
    st_new  |= d_v & ((|d_lat[LF:2]) | d_k.div) & f_dep(i2, d_rd);
    for (int k = 1; k <= LF - 1; k++) st_new |= d_v & d_lat[k+1] & n_lat[k];
  end
  // 番地の範囲: [39]=0 メモリ / [39:38]=10 I/O (キャッシュは見ない) / 11 VRAM
  //   VRAM のロードは、メモリと同じくキャッシュに載せる。ストアは書き通し: io_* へ必ず出し、キャッシュにあればそこも直す (「書いた行」にはしない)。
  //   外れただけのストアは待たずに io_* へ出す。ただし外れの処理が残っている間 (dmq, hold) は列に積む (前のロードが、後のストアの値を読まないように)
  // 外れ: dmq = ロードかストアが外れた (その命令の EX の3サイクル後) / imq = 外れた命令が実行の順番に来た
  //   すぐ hold を立てて、補充が済むまで次の命令を出さない
  logic       dmq, hold, ifdone, e_miss;
  wire logic  imq = e_miss & ~redir;
  always_ff @(posedge clk)
    if ((dmq | imq | hold) & ~rst) stall <= 1'b1;
    else if (rst | redir) stall <= 1'b0;
    else             stall <= stall ? st_hold : (v2 & st_new);

  // ロード/ストアのパイプ。添字 = その命令のEXを0としたサイクル
  logic         pl [0:3], ps [0:4];         // ロード / ストア
  logic [2:0]   psz [0:3];
  logic         psx [0:3];
  logic [39:0]  pad [1:4];
  logic [127:0] sd1, sd [2:4];
  logic [15:0]  sm1;                        // 透過ストアで書くバイト
  logic [15:0]  be [2:4];

  logic         e_valid, e_late, e_br, e_bnz, e_jmp, e_jr, w_valid;
  (* max_fanout = 64 *) logic e_isld;
  logic [5:0]   e_rd, w_rd;
  logic [127:0] w_res;
  logic         miss_a, miss_q;
  logic         pf2, pf3;                   // 必ず列に積むもの: cas
  wire logic    pf1  = (psz[1][2:1] == 2'b11);
  always_ff @(posedge clk) {pf3, pf2} <= {pf2, pf1 & pl[1]};
  wire logic    pio2 = pad[2][39] & ~pad[2][38] & ~pf2;
  wire logic    vsq  = pad[2][39] & pad[2][38] & miss_a & (dmq | hold);   // 列に積む VRAM のストア
  always_ff @(posedge clk) miss_q <= miss_a & ~pio2;
  wire logic    w_we_n = e_valid & ~(e_isld & miss_q) & ~(~e_late & redir) & ~rst;

  // レジスタファイル: 読み出し3口 x 2レーン。書き込み番地は口とレーンごとに複製する (配線が長いため)
  logic [127:0] rd_q [0:2];
  wire logic [5:0] rr_a [0:2];
  assign rr_a[0] = d_ra;
  assign rr_a[1] = d_rb;
  assign rr_a[2] = d_rd;
  for (genvar p = 0; p < 3; p++) begin : g_port
    for (genvar l = 0; l < 2; l++) begin : g_half
      (* ram_style = "distributed" *) logic [63:0] rf [0:63];
      (* dont_touch = "true" *) logic [5:0] wa;
      (* dont_touch = "true" *) logic       we;
      always_ff @(posedge clk) begin
        wa <= e_rd;
        we <= w_we_n;
        if (we) rf[wa] <= w_res[64*l +: 64];
      end
      assign rd_q[p][64*l +: 64] = rf[rr_a[p]];
    end
  end

  wire logic hit_ea = e_valid & (e_rd == d_ra);
  wire logic hit_eb = e_valid & (e_rd == d_rb) & d_use_rb;
  wire logic hit_ec = e_valid & (e_rd == d_rd);
  wire logic hit_wa = w_valid & (w_rd == d_ra);
  wire logic hit_wb = w_valid & (w_rd == d_rb);
  wire logic hit_wc = w_valid & (w_rd == d_rd);

  logic [127:0] e_a, e_b, e_c;
  logic [11:0]  e_off;
  logic [1:0]   e_f;                        // 掛け算と割り算の種類
  logic         e_sgn;                      // 大小を符号つきで比べる
  logic [2:0]   e_xs, e_xo;                 // ext の {符号, 元の幅} / 2サイクルの種類 {shuf, sel, 等しい}
  logic         e_y, e_ymm, e_ypm, e_yct, e_yst;   // 3サイクルの種類 {大小, 並べ替え, 数える, 端で止まる}
  logic [6:0]   e_yf;
  logic         e_fl, e_fs, e_fld, e_fsd, e_fd;           // 小数: 長い道、短い道、割り算の口は小数のほう
  logic [7:0]   e_ff;
  logic         e_y2;                       // shuf2
  logic [1:0]   e_sk;                       // シフトの種類
  logic         iol;
  logic [63:0]  dv_y;
  logic [127:0] e_misc, ml_d;               // 戻り番地、割り算の結果、I/O、やり直したロード (使わないときは0)
  logic [37:0]  e_pc;
  logic [1:0]   e_ew;
  logic         e_mst;
  logic [37:0]  e_tgt;
  (* max_fanout = 32 *) logic       e_fwd_a, e_fwd_b, e_fwd_c;
  (* max_fanout = 32 *) logic       e_sub, e_use_sum;
  (* max_fanout = 32 *) logic [1:0] e_lsel;
  logic [7:0] e_brk;
  // バイパス済みのオペランド
  wire logic [127:0] xa = e_fwd_a ? w_res : e_a;
  wire logic [127:0] xb = e_fwd_b ? w_res : e_b;
  wire logic [127:0] xc = e_fwd_c ? w_res : e_c;
  // 特殊レジスタ。例外の戻り番地などは CTX ごとに16組。書くのは EX で、前の分岐に取り消されなかったときだけ
  logic         e_exc, e_irq, e_rte, e_mts;
  logic [4:0]   e_num;
  logic [37:0]  e_epc;
  logic [31:0]  e_insn;
  logic [2:0]   e_sn;
  logic [28:0]  s_vbr;                      // 番地の [39:11]
  logic [3:0]   ctx;
  logic [37:0]  s_epc [0:15];
  logic [3:0]   s_prev [0:15];
  logic [4:0]   s_cause [0:15];
  logic [31:0]  s_insn [0:15];
  logic [63:0]  s_rd;
  always_comb unique case (d_i[10:8])
    3'd0:    s_rd = {24'd0, s_vbr, 11'd0};
    3'd1:    s_rd = 64'(ctx);
    3'd2:    s_rd = {24'd0, s_epc[ctx], 2'b00};
    3'd3:    s_rd = 64'(s_prev[ctx]);
    3'd4:    s_rd = 64'(s_cause[ctx]);
    default: s_rd = 64'(s_insn[ctx]);
  endcase
  wire logic [3:0] x_ctx = e_irq ? {e_num[2:0], 1'b0} : {ctx[3:1], 1'b1};   // 例外の行き先
  wire logic       x_c   = e_exc & ~redir;
  wire logic       m_c   = e_mts & ~redir;
  wire logic [3:0] x_wa  = e_exc ? x_ctx : ctx;
  always_ff @(posedge clk) begin
    if (x_c | (m_c & (e_sn == 3'd2))) s_epc[x_wa]  <= e_exc ? e_epc : xa[39:2];
    if (x_c | (m_c & (e_sn == 3'd3))) s_prev[x_wa] <= e_exc ? ctx : xa[3:0];
    if (x_c) begin
      s_cause[x_ctx] <= e_num;
      s_insn[x_ctx]  <= e_insn;
    end
    if (rst) ctx <= 4'b1110;
    else if (x_c) ctx <= x_ctx;
    else if (e_rte & ~redir) ctx <= s_prev[ctx];
    else if (m_c & (e_sn == 3'd1)) ctx <= xa[3:0];
    if (rst) s_vbr <= '0;
    else if (m_c & (e_sn == 3'd0)) s_vbr <= xa[39:11];
    o_irq_ack <= x_c & e_irq & ~rst;
    o_irq_n   <= e_num[2:0];
  end
  // 一番高い要求を選び、今の段より高いか (1サイクル前の CTX で) 見ておく
  logic [7:1] irq_r;
  logic [2:0] irq_h;
  always_comb begin
    irq_h = 3'd0;
    for (int n = 1; n <= 7; n++) if (irq_r[n]) irq_h = 3'(n);
  end
  always_ff @(posedge clk) begin
    irq_r <= i_irq & ~{7{rst}};
    irq_q <= (irq_h > ctx[3:1]) & ~rst;
    irq_n <= irq_h;
  end
  always_ff @(posedge clk) begin
    e_valid <= (go & d_k.one) | (ev[1] & ~(efr[1] & redir) & ~rst);
    e_late  <= ev[1];
    e_rd    <= ev[1] ? erd[1] : d_rd;
    e_isld  <= ev[1] & ek[1].ld;
    e_misc  <= ~ev[1] ? {cst, cst | {24'd0, (d_pc1 & {38{d_jmp}}) | (d_rel & {38{d_lpc}}), 2'b00} | (s_rd & {64{d_mfs}})} : ek[1].div ? 128'(dv_y) : ek[1].mi ? ml_d : iol ? 128'(io_rdata) : 128'd0;
    e_exc   <= t_irq | t_syn;
    e_irq   <= t_irq;
    e_num   <= t_irq ? {2'b01, irq_n} : d_und ? 5'd1 : {1'b1, d_i[11:8]};
    e_epc   <= (t_irq | d_und) ? d_pc : d_pc1;
    e_pc    <= d_pc;
    e_insn  <= d_i;
    e_rte   <= go & d_rte;
    e_mts   <= go & d_mts;
    e_sn    <= d_i[10:8];
    e_sys   <= go & d_sys;
    w_sys   <= e_sys;
    e_sk    <= d_i[31] ? d_i[13:12] : d_i[1:0];
    e_jmp   <= (go & ((d_jmp & ~d_p) | d_rte)) | t_irq | t_syn;
    e_jr    <= d_i[27] & d_jmp & ~t_irq & ~t_syn;
    e_f     <= d_i[1:0];
    e_sgn   <= (d_i[3:0] == 4'd1) | (d_i[3:0] == 4'd3) | (d_i[3:0] == 4'd4);
    e_xs    <= d_i[5:3];
    e_xo    <= {d_i[3], ~d_i[3] & d_i[2], d_i[1:0] == 2'd0};
    e_y     <= go & (d_c == C_Y);
    e_yf    <= d_i[6:0];
    e_fl    <= go & d_k.fp;
    e_fs    <= go & d_k.fs & ~d_i[26];
    e_fld   <= go & d_k.fd;
    e_fsd   <= go & d_k.fs & d_i[26];
    e_ff    <= d_i[7:0];
    e_fd    <= d_i[28];
    e_ymm   <= (d_i[6:4] == 3'd1) & (d_i[3:0] <= 4'd6);
    e_ypm   <= (d_i[6:4] == 3'd6) | ((d_i[6:4] == 3'd1) & ((d_i[3:0] == 4'd9) | (d_i[3:0] == 4'd10)));
    e_yct   <= (d_i[6:4] == 3'd1) & (d_i[3:0] >= 4'd11);
    e_yst   <= (d_i[6:4] == 3'd5);
    e_y2    <= (d_i[6:0] == 7'h19);
    e_ew    <= d_i[27:26];
    e_mst   <= d_mst;
    e_br    <= go & d_br;
    e_bnz   <= d_i[28] ^ d_p;                     // 予測したときは、外れたら「取り直す」。行き先は次の命令
    e_miss  <= d_v & d_miss & ~stall & ~redir & ~rst;
    e_tgt   <= (t_irq | t_syn) ? {s_vbr, t_irq ? {2'b01, irq_n} : d_und ? 5'd1 : {1'b1, d_i[11:8]}, 4'd0}
             : d_rte ? s_epc[ctx]
             : d_p ? d_pc1 : d_rel;
    e_off   <= ~d_i[30] ? {d_i[7:0], 4'd0} : d_i[11:0];
    w_valid <= w_we_n;
    w_rd    <= e_rd;
    e_a     <= hit_wa ? w_res : rd_q[0];
    e_b     <= ~d_use_rb ? {2{imm64}} : hit_wb ? w_res : rd_q[1];
    e_c     <= hit_wc ? w_res : rd_q[2];
    e_fwd_a <= hit_ea;
    e_fwd_b <= hit_eb;
    e_fwd_c <= hit_ec;
    e_sub     <= (d_op == 4'd0) & d_i[1] & (~d_i[2] | d_i[0]);           // sub (2) と andn (7)
    e_use_sum <= (((d_op == 4'd0) & ~d_i[2]) | (d_op == 4'd8)) & (d_c == C_ONE) & ~ev[1];
    e_lsel    <= (ev[1] | (d_c != C_ONE) | (d_op[3:1] == 3'b110 & d_op[0]) | (d_op == 4'd14)) ? 2'd3
               : (d_op == 4'd0) ? ((d_i[1:0] == 2'd1) ? 2'd1 : (d_i[1:0] == 2'd2) ? 2'd2 : 2'd0)   // and 4 / or 5 / xor 6 / andn 7
               : (d_op == 4'd10) ? 2'd0 : (d_op == 4'd11) ? 2'd1 : 2'd2;
    unique case (d_i[27:26])
      2'd0:    e_brk <= 8'b1111_1111;
      2'd1:    e_brk <= 8'b0101_0101;
      2'd2:    e_brk <= 8'b0001_0001;
      default: e_brk <= 8'b0000_0001;
    endcase
  end

  // ======== EX: 分岐の判定 ========
  wire logic [39:0] ag = (e_fwd_a ? w_res[39:0] : e_a[39:0]) + {{28{e_off[11]}}, e_off};
  // 要素幅の分だけを見る。それより上は何が入っていてもよい
  wire logic [63:0] cond = e_fwd_a ? w_res[63:0] : e_a[63:0];
  wire logic nz = (cond[7:0] != '0) | ((e_ew >= 2'd1) & (cond[15:8] != '0))
                | ((e_ew >= 2'd2) & (cond[31:16] != '0)) | ((e_ew == 2'd3) & (cond[63:32] != '0));
  always_ff @(posedge clk) begin
    // 取り直し: 命令が外れたらその命令から、ロードやストアが外れたら今 RR にいる命令から (分岐の成立が先)。命令の補充が済んだら、もう一度
    redir    <= ((e_br & (~nz ^ e_bnz)) | e_jmp | e_miss | (dmq & d_v) | ifdone) & ~redir & ~rst;
    redir_m  <= ~((e_br & (~nz ^ e_bnz)) | e_jmp);
    if (~redir & (e_miss | (dmq & d_v))) pcq <= e_miss ? e_pc : d_pc;
    redir_pc <= (e_jmp & e_jr) ? ag[39:2] : e_tgt;
  end

  // ======== EX: 一口命令 ========
  function automatic logic [127:0] f_shuf(logic [127:0] a, b);
    for (int k = 0; k < 16; k++) f_shuf[8*k +: 8] = b[8*k+7] ? 8'd0 : a[{b[8*k +: 4], 3'd0} +: 8];
  endfunction
  // 比較の前半: バイトごとの一致と大小。符号つきは要素の最上位ビットを反転して符号なしで比べる
  logic [15:0] ceq, cgt;
  always_comb for (int k = 0; k < 16; k++) begin
    logic flip;
    flip = e_sgn & ((k & ((1 << e_ew) - 1)) == ((1 << e_ew) - 1));
    ceq[k] = xa[8*k +: 8] == xb[8*k +: 8];
    cgt[k] = {xa[8*k+7] ^ flip, xa[8*k +: 7]} > {xb[8*k+7] ^ flip, xb[8*k +: 7]};
  end
  // 比較の後半: 上のバイトから順に、要素の幅まで2個ずつまとめる
  function automatic logic [127:0] f_cmp(logic [15:0] eq, gt, logic [1:0] ew, logic iseq);
    logic [7:0] e2, g2;
    logic [3:0] e4, g4;
    logic [1:0] e8, g8;
    logic       t;
    for (int k = 0; k < 8; k++) begin e2[k] = eq[2*k+1] & eq[2*k]; g2[k] = gt[2*k+1] | (eq[2*k+1] & gt[2*k]); end
    for (int k = 0; k < 4; k++) begin e4[k] = e2[2*k+1] & e2[2*k]; g4[k] = g2[2*k+1] | (e2[2*k+1] & g2[2*k]); end
    for (int k = 0; k < 2; k++) begin e8[k] = e4[2*k+1] & e4[2*k]; g8[k] = g4[2*k+1] | (e4[2*k+1] & g4[2*k]); end
    for (int k = 0; k < 16; k++) begin
      unique case (ew)
        2'd0:    t = iseq ? eq[k]   : gt[k];
        2'd1:    t = iseq ? e2[k/2] : g2[k/2];
        2'd2:    t = iseq ? e4[k/4] : g4[k/4];
        default: t = iseq ? e8[k/8] : g8[k/8];
      endcase
      f_cmp[8*k +: 8] = {8{t}};
    end
  endfunction
  wire logic [127:0] xsel = (xc & xa) | (~xc & xb);
  logic [127:0] x2r;
  logic [127:0] qa, qb, qs;
  logic [15:0]  qeq, qgt;
  logic [15:0]  xeq, xgt;                   // 比較の結果用の写し (qeq/qgt は min/max も使う)。使わないサイクルは 0
  logic         xiq;
  logic [1:0]   qw;
  always_ff @(posedge clk) begin
    {qa, qb, qs, qeq, qgt, xeq, xgt, xiq, qw} <= {xa, xb, xsel, ceq, cgt, ceq, cgt, e_xo[0], e_ew};
    // 並べ替え、選択、比較のうち、使わない物は 0 にして、後で選ばずに OR する
    if (~(ev[1] & ek[1].x & e_xo[2]))         qb  <= {16{8'h80}};
    if (~(ev[1] & ek[1].x & e_xo[1]))         qs  <= '0;
    if (~(ev[1] & ek[1].x) | (|e_xo[2:1])) {xeq, xgt} <= '0;
  end
  assign x2r = f_shuf(qa, qb) | qs | f_cmp(xeq, xgt, qw, xiq);

  // ======== EX: 3サイクルの一口命令。y* = 1段目の後のレジスタ、yr = 2段目の後 (使わないサイクルは0) ========
  (* keep = "true" *) logic [127:0] ya, yb;
  logic         y_v, y_mm, y_max, y_pm, y_ct, y_msk, y_dir, y_st, y_avg, y_ssg, y_sub;
  logic [1:0]   yw;
  // 並べ替え: 32バイトから拾う番号
  logic [5:0]   yix [0:15];
  // 数える: バイトごとの {全部0, 数}
  logic [15:0]  ybz;
  logic [15:0][2:0] ybc;
  // 端で止まる足し引き: 16bit ごとの桁上げの鎖。バイトは {見張り, 8bit, 入口}
  logic [7:0]   ysm [0:15];
  logic [15:0]  yco, yas, ybs;              // 桁上げ、a と (反転後の) b の符号
  always_ff @(posedge clk) begin
    y_v   <= e_y & ~redir & ~rst;
    y_mm  <= e_ymm;
    y_max <= ~e_yf[0];
    y_pm  <= e_ypm;
    y_ct  <= e_yct;
    y_msk <= (e_yf[2:0] == 3'd3);
    y_dir <= e_yf[0];                       // 1: 下から (ctz)
    y_st  <= e_yst;
    y_avg <= e_yf[2];
    y_ssg <= ~e_yf[0];
    y_sub <= e_yf[1];
    yw    <= e_ew;
    {ya, yb} <= e_y2 ? {xc, xa} : {xa, xb};   // shuf2 は rd が下、ra が上
    for (int k = 0; k < 16; k++)
      yix[k] <= e_yf[6] ? 6'(k) + 6'(e_yf[3:0]) : e_yf[1] ? 6'(k & ((1 << e_ew) - 1)) : {xb[8*k+7], xb[8*k +: 5]};
    for (int k = 0; k < 16; k++) begin
      logic [7:0] t;
      for (int j = 0; j < 8; j++) t[j] = e_yf[0] ? xa[8*k+7-j] : xa[8*k+j];
      ybz[k] <= (t == '0);
      ybc[k] <= t[7] ? 3'd0 : t[6] ? 3'd1 : t[5] ? 3'd2 : t[4] ? 3'd3 : t[3] ? 3'd4 : t[2] ? 3'd5 : t[1] ? 3'd6 : t[0] ? 3'd7 : 3'd0;
    end
    for (int g = 0; g < 8; g++) begin
      logic [15:0] a, b;
      logic [19:0] u, v, z;
      logic        ci, mid;
      a   = xa[16*g +: 16];
      b   = xb[16*g +: 16] ^ {16{e_yf[1]}};
      ci  = e_yf[1] | e_yf[2];              // 引き算と平均
      mid = ~e_ew[0];                       // 8bit: まん中で切る
      u   = {1'b0, a[15:8], mid ? ci : 1'b1, ~mid, a[7:0], ci};
      v   = {1'b0, b[15:8], mid & ci,        1'b0, b[7:0], ci};
      z   = u + v;
      ysm[2*g]   <= z[8:1];
      ysm[2*g+1] <= z[18:11];
      yco[2*g]   <= mid ? z[9] : z[19];
      yco[2*g+1] <= z[19];
      yas[2*g]   <= mid ? a[7] : a[15];
      ybs[2*g]   <= mid ? b[7] : b[15];
      yas[2*g+1] <= a[15];
      ybs[2*g+1] <= b[15];
    end
  end
  // 数える: 2つずつまとめる。{全部0, 数} をそのまま数と読むと、全部0のとき幅になる
  function automatic logic [127:0] f_cnt(logic [15:0] z0, logic [15:0][2:0] c0, logic dir, logic [1:0] ew);
    logic [7:0] z1; logic [7:0][3:0] c1;
    logic [3:0] z2; logic [3:0][4:0] c2;
    logic [1:0] z3; logic [1:0][5:0] c3;
    logic       f;
    for (int k = 0; k < 8; k++) begin
      f = dir ? z0[2*k] : z0[2*k+1];
      z1[k] = z0[2*k] & z0[2*k+1];
      c1[k] = {f & ~z1[k], (f ^ dir) ? c0[2*k] : c0[2*k+1]};
    end
    for (int k = 0; k < 4; k++) begin
      f = dir ? z1[2*k] : z1[2*k+1];
      z2[k] = z1[2*k] & z1[2*k+1];
      c2[k] = {f & ~z2[k], (f ^ dir) ? c1[2*k] : c1[2*k+1]};
    end
    for (int k = 0; k < 2; k++) begin
      f = dir ? z2[2*k] : z2[2*k+1];
      z3[k] = z2[2*k] & z2[2*k+1];
      c3[k] = {f & ~z3[k], (f ^ dir) ? c2[2*k] : c2[2*k+1]};
    end
    f_cnt = '0;
    unique case (ew)
      2'd0:    for (int k = 0; k < 16; k++) f_cnt[8*k  +: 4] = {z0[k], c0[k]};
      2'd1:    for (int k = 0; k < 8; k++)  f_cnt[16*k +: 5] = {z1[k], c1[k]};
      2'd2:    for (int k = 0; k < 4; k++)  f_cnt[32*k +: 6] = {z2[k], c2[k]};
      default: for (int k = 0; k < 2; k++)  f_cnt[64*k +: 7] = {z3[k], c3[k]};
    endcase
  endfunction
  function automatic logic [15:0] f_msk(logic [127:0] a, logic [1:0] ew);
    f_msk = '0;
    for (int k = 0; k < 16; k++) if (k < (16 >> ew)) f_msk[k] = a[(((k + 1) << ew) * 8 - 1) & 127];
  endfunction
  logic [127:0] yr, y_o;
  always_comb begin
    logic [127:0] g, c;
    logic [255:0] ba;
    ba = {yb, ya};
    g  = f_cmp(qeq, qgt, yw, 1'b0);
    c  = y_msk ? 128'(f_msk(ya, yw)) : f_cnt(ybz, ybc, y_dir, yw);
    y_o = '0;
    for (int k = 0; k < 16; k++) begin
      logic ov;
      logic [7:0] sv, av;
      logic top;
      top = yw[0] ? k[0] : 1'b1;            // 要素の一番上のバイト
      ov  = y_ssg ? (yas[k] == ybs[k]) & (yas[k] != ysm[yw[0] ? (k | 1) : k][7]) : (yco[k] ^ y_sub);
      sv  = y_ssg ? {8{~yas[k]}} ^ {top, 7'd0} : {8{~y_sub}};
      av  = {top ? yco[k] : ysm[k | 1][0], ysm[k][7:1]};
      y_o[8*k +: 8] = (((g[8*k] ^ y_max) ? yb[8*k +: 8] : ya[8*k +: 8]) & {8{y_mm}})
                    | (ba[{yix[k][4:0], 3'd0} +: 8] & {8{y_pm & ~yix[k][5]}})
                    | (c[8*k +: 8] & {8{y_ct}})
                    | ((y_avg ? av : ov ? sv : ysm[k]) & {8{y_st}});
    end
  end
  always_ff @(posedge clk) yr <= y_o & {128{y_v}};

  // ======== EX: シフトと掛け算 ========
  logic [127:0] shr, mur, fq;
  for (genvar l = 0; l < 2; l++) begin : g_sm
    simd_shift #(.SREG(SREG)) u_sh (.clk, .en(ev[1] & ek[1].sh), .a(xa[64*l +: 64]), .n(xb[5:0]), .ew(e_ew), .kind(e_sk), .xs(e_xs), .y(shr[64*l +: 64]));
    simd_mul u_mul (.clk, .en(ev[1] & ek[1].mul), .a(xa[64*l +: 64]), .b(xb[64*l +: 64]), .ew(e_ew), .hi(|e_f), .sgn(e_f[1]), .y(mur[64*l +: 64]));
  end

  logic        iv_soon, iv_done, fv_soon, fv_done, gv_soon, gv_done;
  logic [1:0]  u_isf, u_sel;                // {f64 か, 小数か}
  logic [63:0] iv_y;
  logic [31:0] fv_y;
  logic [63:0] gv_y;
  divider u_div (.clk, .rst, .start(u_new & ~redir & ~e_fd), .a(xa[63:0]), .b(xb[63:0]), .ew(e_ew), .f(e_f),
                 .soon(iv_soon), .done(iv_done), .y(iv_y));
  fp_div u_fdiv (.clk, .rst, .start(u_new & ~redir & e_fd & ~e_ew[0]), .sq(e_ff[0]), .a(xa[31:0]), .b(xb[31:0]), .soon(fv_soon), .done(fv_done), .y(fv_y));
  always_ff @(posedge clk) begin
    if (u_new & ~redir) u_isf <= {e_ew[0], e_fd};
    if (u_fire) u_sel <= u_isf;             // 列に入った後は、次の割り算が始まっても変えない
  end
  fp_div #(.E(11), .M(52)) u_ddiv (.clk, .rst, .start(u_new & ~redir & e_fd & e_ew[0]), .sq(e_ff[0]), .a(xa[63:0]), .b(xb[63:0]), .soon(gv_soon), .done(gv_done), .y(gv_y));
  assign dv_soon = iv_soon | fv_soon | gv_soon;
  assign dv_done = iv_done | fv_done | gv_done;
  assign dv_y    = ~u_sel[0] ? iv_y : u_sel[1] ? gv_y : 64'(fv_y);

  // ======== EX: 小数 ========
  fpu u_fpu (.clk, .rst, .v_l(e_fl & ~redir), .v_s(e_fs & ~redir), .v_ld(e_fld & ~redir), .v_sd(e_fsd & ~redir), .f(e_ff), .a(xa), .b(xb), .c(xc), .q(fq));

  // ======== EX: アドレス計算とストアのデータ ========
  logic [127:0] sal;
  logic [15:0]  sbe;
  always_comb begin                         // サイクル1: 要素を全部の位置へ写し、書くバイトを選ぶ
    unique case (psz[1])
      3'd0:    begin sal = {16{sd1[7:0]}};  sbe = 16'h0001 << pad[1][3:0]; end
      3'd1:    begin sal = {8{sd1[15:0]}};  sbe = 16'h0003 << {pad[1][3:1], 1'b0}; end
      3'd2:    begin sal = {4{sd1[31:0]}};  sbe = 16'h000f << {pad[1][3:2], 2'b0}; end
      3'd3:    begin sal = {2{sd1[63:0]}};  sbe = 16'h00ff << {pad[1][3], 3'b0}; end
      default: begin sal = sd1;             sbe = 16'hffff; end
    endcase
  end
  always_ff @(posedge clk) begin
    pl[0]  <= go & d_ld;
    ps[0]  <= go & d_st;
    psz[0] <= ~d_i[30] ? {1'b1, d_i[27:26]} : d_i[13] ? 3'd4 : {1'b0, d_i[27:26]};      // 4 = 16バイト、6 / 7 = cas.w / cas.d
    psx[0] <= d_i[12] & d_i[30];
    pl[1]  <= pl[0] & ~redir & ~rst;
    ps[1]  <= ps[0] & ~redir & ~rst;
    psz[1] <= psz[0];
    psx[1] <= psx[0];
    pad[1] <= {ag[39:4], ag[3:0] & ~((4'd1 << psz[0][1:0]) - 4'd1) & {4{psz[0] != 3'd4}}};   // 揃っていない番地は、下の桁を無視する
    sd1    <= {(psz[0][2:1] == 2'b11) ? xb[63:0] : xc[127:64], xc[63:0]};                 // cas は {比べる値, 新しい値}
    for (int b = 0; b < 16; b++) sm1[b] <= ~e_mst | xb[8*b+7];
    pl[2]  <= pl[1] & ~rst;
    ps[2]  <= ps[1] & ~rst;
    ps[3]  <= ps[2] & ~miss_a & ~pio2 & ~rst;
    ps[4]  <= ps[3] & ~rst;
    for (int i = 2; i <= 4; i++) pad[i] <= pad[i-1];
    pl[3]  <= pl[2] & ~rst;
    for (int i = 2; i <= 3; i++) {psz[i], psx[i]} <= {psz[i-1], psx[i-1]};
    {sd[2], be[2]} <= {sal, sbe & sm1};
    for (int i = 3; i <= 4; i++) {sd[i], be[i]} <= {sd[i-1], be[i-1]};
  end

  // ======== データキャッシュ ========
  (* ram_style = "block" *) logic [127:0] dmem [0:2047];
  (* ram_style = "block" *) logic [25:0]  dtag [0:511];
  logic [127:0] m1, m2;
  logic [25:0]  t1, t2;
  initial for (int i = 0; i < 512; i++) dtag[i] = '0;
  // 口A: ストア、補充、追い出しの読み出し / 口B: ロード
  wire logic [10:0]  wr_a  = qd_sel ? q_addr[14:4] : pad[3][14:4];
  wire logic [15:0]  wr_be = qd_sel ? qd_be : be[3] & {16{ps[3]}};
  wire logic [127:0] wr_d  = qd_sel ? q_data : sd[3];
  logic [127:0] a1, a2;
  logic [25:0]  ta1, ta2;
  always_ff @(posedge clk) begin
    for (int b = 0; b < 16; b++) if (wr_be[b]) dmem[wr_a][8*b +: 8] <= wr_d[8*b +: 8];
    a1 <= dmem[wr_a];
    a2 <= a1;
  end
  always_ff @(posedge clk) begin
    if (qdt_we) dtag[q_addr[14:6]] <= {1'b1, q_addr[39:15]};
    ta1 <= dtag[q_addr[14:6]];
    ta2 <= ta1;
  end
  always_ff @(posedge clk) begin
    m1 <= dmem[ag[14:4]];
    m2 <= m1;
    t1 <= dtag[ag[14:6]];
    t2 <= t1;
  end
  assign miss_a = pf2 | (t2 != {1'b1, pad[2][39:15]});
  always_ff @(posedge clk) dmq <= ((pl[2] & ~pio2) | (ps[2] & (~pad[2][39] | vsq))) & miss_a & ~rst;
  assign o_dmiss = dmq;

  // ストアからの転送: ロードのサイクル1で比べ、2で差し替える。新しいストアを優先
  logic [15:0]  fs;
  logic [127:0] fd;
  logic         same [2:4];
  always_comb for (int i = 2; i <= 4; i++) same[i] = ps[i] & (pad[i][39:4] == pad[1][39:4]);
  always_ff @(posedge clk) for (int b = 0; b < 16; b++) begin
    fs[b] <= (same[2] & be[2][b]) | (same[3] & be[3][b]) | (same[4] & be[4][b]);
    fd[8*b +: 8] <= (same[2] & be[2][b]) ? sd[2][8*b +: 8]
                  : (same[3] & be[3][b]) ? sd[3][8*b +: 8] : sd[4][8*b +: 8];
  end

  // ======== ALN ========
  logic [3:0]   off, top;
  logic         is16, ge2, ge4, ge8, sx, sg;
  logic [127:0] mm, al;
  logic [15:0]  msb;
  always_ff @(posedge clk) begin
    off  <= (psz[1] == 3'd4) ? 4'd0 : pad[1][3:0];
    top  <= pad[1][3:0] | ((4'd1 << psz[1][1:0]) - 4'd1);
    is16 <= (psz[1] == 3'd4);
    ge2  <= (psz[1] >= 3'd1);
    ge4  <= (psz[1] >= 3'd2);
    ge8  <= (psz[1] >= 3'd3);
    sx   <= psx[1];
  end
  always_comb begin
    for (int b = 0; b < 16; b++) begin
      mm[8*b +: 8] = fs[b] ? fd[8*b +: 8] : m2[8*b +: 8];
      msb[b] = mm[8*b+7];
    end
    sg = sx & msb[top];
    al[7:0]    = mm[{off, 3'd0} +: 8];
    al[15:8]   = ge2 ? mm[{off[3:1], 4'd8} +: 8]   : {8{sg}};
    al[31:16]  = ge4 ? mm[{off[3:2], 5'd16} +: 16] : {16{sg}};
    al[63:32]  = ge8 ? mm[{off[3], 6'd32} +: 32]   : {32{sg}};
    al[127:64] = mm[127:64] & {64{is16}};
  end

  // ======== 結果 ========
  logic [127:0] al_q;
  assign iol      = pl[2] & pio2;       // I/O のロード: キャッシュ側を0にして、e_misc に載せる
  assign io_re    = pl[1] & pad[1][39] & ~pad[1][38] & ~pf1;
  assign io_raddr = pad[1];
  typedef struct packed { logic ld, sx; logic [2:0] sz; logic [5:0] rd; logic [39:0] a; logic [15:0] be; logic [127:0] d; } mq_t;
  mq_t          h;                            // 外れたロード/ストアの列の先頭 (レジスタに出したもの)
  logic         c_vst;                        // 積んでおいた VRAM のストアをやり直す
  always_ff @(posedge clk) if (iol | ~(ev[1] & ek[1].ld)) al_q <= '0; else al_q <= al;
  wire logic [127:0] lng = al_q | x2r | shr | mur | yr | fq | e_misc;            // どれも、使わないサイクルは 0

  for (genvar l = 0; l < 2; l++) begin : g_lane
    simd_lane u_lane (
      .clk, .a_q(e_a[64*l +: 64]), .b_q(e_b[64*l +: 64]), .fwd_a(e_fwd_a), .fwd_b(e_fwd_b),
      .sub(e_sub), .brk(e_brk), .lsel(e_lsel), .use_sum(e_use_sum),
      .long_q(lng[64*l +: 64]), .res_q(w_res[64*l +: 64]));
  end
  always_ff @(posedge clk) begin
    o_valid <= w_valid & ~rst;
    o_imiss <= imq & ~rst;
    io_we   <= ((ps[2] & pad[2][39] & ~vsq) | c_vst) & ~rst;
    io_addr <= c_vst ? h.a  : pad[2];
    io_be   <= c_vst ? h.be : be[2];
    io_data <= c_vst ? h.d  : sd[2];
    o_rd    <= w_rd;
    o_data  <= w_res;
  end

  // ======== 補充の係 ========
  // 外れたロードとストアの列。1度に外れるのは4つまで (最初の1つと、その後ろの3命令)
  (* ram_style = "distributed" *) mq_t mq [0:7];
  logic [2:0] mwp, mrp;
  logic       cas_wr, cas_eq;
  mq_t        cw;
  wire logic  h_cas = h.ld & (h.sz[2:1] == 2'b11);
  wire logic  h_x   = h.a[39] & ~h.a[38];
  always_ff @(posedge clk) begin
    if (dmq | cas_wr) mq[dmq ? mwp : mrp] <= dmq ? '{ld: pl[3], sx: psx[3], sz: psz[3], rd: e_rd, a: pad[3], be: be[3], d: sd[3]} : cw;
    // 一致した cas は、その場で「外れたストア」に変えて、もう一度やる。中身は前もってレジスタに作っておく
    cas_wr <= (st == S_CMP) & (n == 4'd3) & cas_eq & ~rst;
    cw <= '{ld: 1'b0, sx: 1'b0, sz: h.sz, rd: h.rd, a: h.a, be: h.sz[0] ? 16'h00ff << {h.a[3], 3'd0} : 16'h000f << {h.a[3:2], 2'd0},
            d: h.sz[0] ? {2{h.d[63:0]}} : {4{h.d[31:0]}}};
    if (rst) mwp <= '0; else if (dmq) mwp <= mwp + 3'd1;
    h <= mq[mrp];
  end
  // 書いた行の印
  logic       cd_d, cd_dv, c_st;            // 印を書く / その値 / やり直したストアを書いた
  (* ram_style = "distributed" *) logic dty [0:511];
  logic       dw, dwv, dq;
  logic [8:0] dwa;
  always_ff @(posedge clk) begin
    if (dw) dty[dwa] <= dwv;
    dq  <= dty[q_addr[14:6]];
    dw  <= (rst & fd_we) | (ps[3] & ~pad[3][39]) | cd_d;
    dwv <= rst | ps[3] | cd_dv;
    dwa <= rst ? f_addr[14:6] : ps[3] ? pad[3][14:6] : c_addr[14:6];
  end
  // ストアした行が命令キャッシュにもあれば無効にする。タグの写しを引いて比べる
  (* ram_style = "block" *) logic [25:0] itag2 [0:511];
  initial for (int i = 0; i < 512; i++) itag2[i] = '0;
  logic [33:0] s0, s1, s2;
  logic        sv0, sv1, sv2;
  logic [25:0] it2a, it2b;
  always_ff @(posedge clk) begin
    if (qit_we) itag2[qit_ix] <= {qit_v, qit_tag};
    sv0 <= (ps[3] | c_st) & ~rst;
    s0  <= ps[3] ? pad[3][39:6] : c_addr[39:6];
    it2a <= itag2[s0[8:0]];
    {sv1, s1} <= {sv0 & ~rst, s0};
    it2b <= it2a;
    {sv2, s2} <= {sv1 & ~rst, s1};
    sn_kill <= sv2 & (it2b == {1'b1, s2[33:9]}) & ~rst;
    sn_ix   <= s2[8:0];
  end

  // 急ぐ道 (データが外れたとき)。T = 外れた命令の EX からのサイクル。dmq は T3
  //   T3: すぐ1行を頼む / T4-8 S_F1: 追い出す行を控え (vb) へ読み始める。先に出た3命令のストアは T6 までに書き終わる
  //   T9-: S_FILL: 届いた順に書く。書いた行だったかどうかは、ここの1サイクル目に分かる。控えはその後、裏でメモリへ送る (vbusy)
  //   最後の1つと同時にタグも書く -> S_ACC -> 控え (fb) から取り出して S_FIRE。命令を出すのはその3サイクル後から
  // 命令が外れたときは急がず、先に出た命令、ストア、無効化が全部済むのを待ってから
  typedef enum logic [3:0] { S_IDLE, S_PICK, S_HEAD, S_TAG, S_REQ, S_F1, S_EVR, S_FILL, S_FTAG, S_ACC, S_LD, S_FIRE, S_DONE, S_X, S_CMP } st_t;
  st_t         st;
  logic [3:0]  n;                           // 待つサイクル
  logic [2:0]  t;                           // S_F1 の中の何サイクル目か
  logic [1:0]  wn, iw;                      // 16バイトの番号、命令の番号
  logic        ipend, isi, hv;              // 命令の補充が要る / 今は命令の番 / 受け取った16バイトを命令キャッシュへ書いている途中
  logic [33:0] la;                          // 補充する行
  logic [24:0] vt;                          // 追い出す行のタグ
  logic [127:0] ibuf;
  logic        pend_i;                      // この回に命令の補充があった (終わったら取り直す)
  logic        dlv, fbv, hsl, lsrc;         // la の行はデータキャッシュにある / fb の中身はその行と同じ / 列の先頭はその行 / fb から取る
  (* ram_style = "distributed" *) logic [127:0] fb [0:3];     // 届いた行の写し
  (* ram_style = "distributed" *) logic [127:0] vb [0:3];     // 追い出す行の控え
  logic        vbusy, vcap;                 // 控えを送り終わっていない / 控えに読み込み中
  logic [1:0]  vw, vr;
  logic [8:0]  vix;
  logic [24:0] vtg;
  logic [127:0] fbq;
  assign m_rpop = (st == S_FILL) & m_rvalid & ~hv;
  assign       c_vst  = (st == S_ACC) & ~h.ld & h.a[39];
  wire logic   same_l = ta2 == {1'b1, la[33:9]};
  wire logic   free   = ~vbusy & ~m_valid;
  wire logic   more   = ((mrp + 3'd1) != mwp) | ipend;
  wire logic   fire   = (st == S_FIRE) & ~ev[4];               // 列の2番目が、入るサイクルに空いている
  wire logic   xdone  = (st == S_X) & x_req & x_ack;
  wire logic   popq   = (fire & ~h_cas) | ((st == S_ACC) & ~h.ld) | (xdone & ~h.ld) | ((st == S_CMP) & (n == 4'd3) & ~cas_eq);
  logic [127:0] xq;                         // I/O の cas で読んだ値
  logic        xsrc;
  assign x_we = ~h.ld;
  assign x_addr = h.a;
  assign x_be = h.be;
  assign x_wdata = h.d;
  always_ff @(posedge clk) begin
    if (m_rpop) fb[wn] <= m_rdata;
    if (vcap) vb[vw] <= a2;
    fbq <= fb[h.a[5:4]];
    hsl <= h.a[39:6] == la;
  end
  always_ff @(posedge clk) begin
    {ci_we, cit_we, cd_sel, cdt_we, cd_be, cd_d, c_st, mi_fire, ifdone} <= '0;
    if (n != 0) n <= n - 4'd1;
    if (m_valid & m_ready) m_valid <= 1'b0;
    if (imq) ipend <= 1'b1;
    if (dmq | imq) hold <= 1'b1;
    // 控えを読み込み、メモリへ送る
    vcap <= (st == S_F1) & (t == 3'd4) | vcap & (vw != 2'd3);
    vw   <= vcap ? vw + 2'd1 : 2'd0;
    if (vbusy & ~m_valid) begin
      m_valid <= 1'b1; m_we <= 1'b1; m_addr <= {vtg, vix, vr, 4'd0}; m_wdata <= vb[vr];
      vr <= vr + 2'd1;
      if (vr == 2'd3) vbusy <= 1'b0;
    end
    unique case (st)
      S_IDLE: if (dmq & ~hold & ~pf3) begin
        la <= pad[3][39:6]; c_addr <= pad[3]; isi <= 1'b0; t <= 3'd0;
        if (free) begin m_valid <= 1'b1; m_we <= 1'b0; m_addr <= {pad[3][39:6], 6'd0}; st <= S_F1; end
        else st <= S_REQ;
      end else if (hold) begin st <= S_PICK; n <= ipend ? 4'd10 : 4'd4; end
      S_PICK: if (n == 0) begin                                      // 次の仕事: 列の先頭、なければ命令の補充、なければ終わり
        isi <= (mrp == mwp);
        st  <= (mrp != mwp) ? (h_x ? S_X : dlv & hsl ? S_ACC : S_HEAD) : ipend ? S_HEAD : S_DONE;
      end
      S_HEAD: if (~vbusy) begin
        la     <= isi ? pcq[37:4] : h.a[39:6];
        c_addr <= isi ? {pcq[37:4], 6'd0} : h.a;
        dlv <= 1'b0; fbv <= 1'b0;
        st <= S_TAG; n <= 4'd4;
      end
      S_TAG: if (n == 0) begin
        vt    <= ta2[24:0];
        wn    <= '0;
        // 命令: データキャッシュに書いた行があれば、先に書き戻してから読む / データ: 先に読みを頼み、待つ間に追い出す
        if (isi) begin st <= (same_l & dq) ? S_EVR : S_REQ; n <= 4'd4; c_addr[5:4] <= '0; end
        else begin st <= same_l ? S_ACC : S_REQ; dlv <= same_l; end
      end
      S_REQ: if (free) begin
        m_valid <= 1'b1; m_we <= 1'b0; m_addr <= {la, 6'd0};
        t <= 3'd1;
        st <= isi ? S_FILL : S_F1;
      end
      S_F1: begin
        t <= t + 3'd1;
        wn <= '0;
        if (t != 3'd0) begin cd_sel <= 1'b1; c_addr[5:4] <= 2'(t - 3'd1); end
        if (t == 3'd4) st <= S_FILL;
      end
      S_EVR: begin cd_sel <= 1'b1; if (n == 0 & ~m_valid) begin      // 命令の行が、データキャッシュに書いたまま残っている: 16バイトずつ読んで送る
        m_valid <= 1'b1; m_we <= 1'b1; m_addr <= {vt, la[8:0], wn, 4'd0}; m_wdata <= a2;
        wn <= wn + 2'd1; c_addr[5:4] <= wn + 2'd1; n <= 4'd4;
        if (wn == 2'd3) begin
          st <= S_REQ;
          cd_d <= 1'b1; cd_dv <= 1'b0;                               // 書き戻したので、きれい
        end
      end end
      S_FILL: begin
        if (hv) begin
          ci_we <= 1'b1; c_addr <= {la, wn, iw, 2'd0}; c_data <= 128'(ibuf[31:0]); ibuf <= {32'd0, ibuf[127:32]};
          iw <= iw + 2'd1;
          if (iw == 2'd3) begin hv <= 1'b0; wn <= wn + 2'd1; if (wn == 2'd3) st <= S_FTAG; end
        end else if (m_rvalid) begin
          if (isi) begin ibuf <= m_rdata; hv <= 1'b1; iw <= '0; end
          else begin
            c_addr <= {la, wn, 4'd0}; c_data <= m_rdata; cd_sel <= 1'b1; cd_be <= '1;
            wn <= wn + 2'd1;
            if (wn == 2'd3) begin cdt_we <= 1'b1; cd_d <= 1'b1; cd_dv <= 1'b0; dlv <= 1'b1; fbv <= 1'b1; st <= S_ACC; end
          end
        end
        t <= 3'd0;
        if (t == 3'd5) begin vbusy <= ta2[25] & dq; vr <= '0; vtg <= ta2[24:0]; vix <= la[8:0]; end
      end
      S_FTAG: begin                                                   // 命令の行のタグ
        c_addr <= {la, 6'd0};
        cit_we <= 1'b1; ipend <= 1'b0; st <= S_DONE; n <= 4'd4;
      end
      S_ACC: begin                                                    // やり直す
        c_addr <= h.a; c_data <= h.d; cd_sel <= 1'b1; lsrc <= fbv; xsrc <= 1'b0;
        if (h.ld) begin st <= S_LD; n <= fbv ? 4'd0 : 4'd4; end
        else begin cd_be <= h.be; cd_d <= 1'b1; cd_dv <= ~h.a[39]; c_st <= 1'b1; fbv <= 1'b0; end
      end
      S_LD: begin cd_sel <= 1'b1; if (n == 0) st <= S_FIRE; end
      S_FIRE: if (fire) begin mi_fire <= 1'b1; mi_rd <= h.rd; st <= S_CMP; n <= 4'd4; end      // cas でなければ、下の popq が行き先を決める
      S_CMP: if (n == 0) st <= h_x ? S_X : S_ACC;                     // cas: 4 比べる / 3 違えば終わり、同じなら列を書き換える / 0 書く
      S_X: begin                                                      // I/O の cas: 頼んで、返事を待つ
        x_req <= ~xdone;
        x_lock <= 1'b1;
        if (xdone) begin xsrc <= 1'b1; st <= S_LD; n <= 4'd0; end
      end
      S_DONE: if (n == 0) begin hold <= 1'b0; ifdone <= isi & ~ipend & pend_i; dlv <= 1'b0; fbv <= 1'b0; st <= S_IDLE; end
      default: st <= S_IDLE;
    endcase
    if (popq) begin x_lock <= 1'b0; mrp <= mrp + 3'd1; st <= more ? S_PICK : S_DONE; n <= more ? 4'd2 : 4'd0; end
    pend_i <= (st == S_IDLE) ? 1'b0 : pend_i | ipend;
    if (rst) begin
      st <= S_IDLE; {hold, ipend, m_valid, hv, mi_fire, ifdone, vbusy, vcap, dlv, fbv, x_req, x_lock} <= '0; mrp <= '0; n <= '0;
    end
  end

  // やり直したロードの整列 (急がない)
  logic [127:0] lsh;
  logic [63:0]  lx;
  always_comb begin
    lx = lsh[63:0];
    unique case (h.sz)
      3'd0: lx = {{56{h.sx & lsh[7]}}, lsh[7:0]};
      3'd1: lx = {{48{h.sx & lsh[15]}}, lsh[15:0]};
      3'd2, 3'd6: lx = {{32{h.sx & lsh[31]}}, lsh[31:0]};
      default: ;
    endcase
  end
  wire logic [127:0] lraw = xsrc ? xq : lsrc ? fbq : a2;
  always_ff @(posedge clk) begin
    if (xdone) xq <= x_rdata;
    cas_eq <= (ml_d[31:0] == h.d[95:64]) & (~h.sz[0] | (ml_d[63:32] == h.d[127:96]));
    lsh <= (h.sz == 3'd4) ? lraw : lraw >> {h.a[3:0], 3'd0};
    if (st == S_FIRE) ml_d <= (h.sz == 3'd4) ? lsh : 128'(lx);
  end
endmodule
`default_nettype wire
