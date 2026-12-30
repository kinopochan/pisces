`timescale 1ns/1ps
// int_core の自己検査: でたらめなプログラムを逐次実行の参照モデルと比べる。
// 結果は順序が入れ替わる (ロードの後のALUが先に書く) ので、レジスタごとの列で照合する
//   r56, r57: データ領域を指す (固定) / r58: 同じ行の別の番地 (ストアは外れて何も起きない) / r59: ポインタの表
//   r52, r53, r54: 割り込みハンドラ専用 (いつ入るか決まらないので照合しない。r52 は入った回数) / r48..r51: 未実装命令と trap のハンドラ
//   r60, r61: 表から読んだポインタ / r62: 呼び出しの戻り番地
module tb_int_core;
  import "DPI-C" function int unsigned fpref(input int f, input int unsigned a, b, c);
  import "DPI-C" function longint unsigned fprefd(input int f, input longint unsigned a, b, c);
  parameter int SREG = 0, PROGS = 400, SMD = 16, SEED = 1, DECN = 2000000;
  parameter DUMP = "";                      // 参照モデルの足跡を書き出すファイル (emu/emu -c で照合する)
  localparam int FP = (PROGS >= 200) ? PROGS * 3 / 4 : PROGS / 6;   // 回数の下限の元 (400 本で 300、120 本で 20)
  localparam int WORDS = 512, STEPS = 2000;
  localparam logic [24:0] T = 25'h05a5a5a;
  // 使う番地は4か所: 0..32767 (命令と表)、T、T+1 (同じ行、違うタグ)、J (捨て場。追い出されても誰も見ない)。それぞれ 32KB
  localparam logic [24:0] J = 25'h0012345;
  // VRAM の試験 (vr = 1): T+1 の代わりに V を使う。[39:38] = 11 なので、ストアは io_* に出て、ロードはキャッシュに載るはず
  localparam logic [24:0] V = 25'h1800003;
  bit vr = 0;
  localparam int TAB = 8192;                // ポインタの表 (下の 32KB の中)
  function automatic int mi(logic [39:0] a); // 番地 -> 参照モデルの添字。範囲外は -1
    if (a[39:15] == 0) return int'(a[14:0]);
    if (a[39:15] == T) return 32768 + int'(a[14:0]);
    if (a[39:15] == (vr ? V : T + 25'd1)) return 65536 + int'(a[14:0]);
    return -1;
  endfunction

  logic clk = 0, rst = 1;
  always #2 clk = ~clk;
  logic fi_we = 0, fd_we = 0, o_valid, o_imiss, o_dmiss;
  logic [39:0] f_addr = 0;
  logic [127:0] f_data = 0, o_data;
  logic [5:0] o_rd;
  logic [7:1] i_irq = 0;
  logic o_irq_ack;
  logic io_we; logic [39:0] io_addr; logic [15:0] io_be; logic [127:0] io_data;
  // I/O 役: 読むと、番地と「何回目の読み出しか」で決まる値を返す。余分に読んでも足りなくても、次の値がずれて分かる
  logic io_re; logic [39:0] io_raddr; logic [63:0] io_rdata;
  int ior = 0, iow = 0, m_ior = 0, iors = 0, iows = 0;
  typedef struct packed { logic [39:0] a; logic [15:0] be; logic [127:0] d; } iow_t;
  iow_t ioq [$];
  iow_t voq [0:511][$];                     // VRAM へのストア。行の中では順番どおり、行どうしの順番は約束しない
  int vws = 0, vrs = 0, vqs = 0, vleft = 0;
  function automatic logic [63:0] iov(logic [39:0] a, int n);
    return {a[31:0] ^ 32'h5a5a1234, 32'(n) * 32'd2654435761};
  endfunction
  logic [2:0] o_irq_n;
  bit irq_on = 0;
  int acks = 0, icnt = 0, nests = 0, irqs = 0, traps = 0, unds = 0;
  int errors = 0, checked = 0, left = 0, want = 0, got = 0, cyc = 0, last = 0, gap = 0;
  // メモリ役: 要求を順に受け、でたらめな間をあけて返す。プログラムの外の命令を取りに来たら、返事をしない (試験の終わり)
  logic m_valid, m_ready = 0, m_we, m_rvalid = 0, m_rpop;
  logic [39:0] m_addr; logic [127:0] m_wdata, m_rdata;
  logic [127:0] dram [0:6143];
  bit endreq = 0; int rdly = 0, rk = 0, ra = 0, fills = 0, wbs = 0, ifills = 0, dmiss = 0; bit rbusy = 0, burst = 0, clog = 0;
  always @(posedge clk) begin
    if ($urandom_range(60) == 0) clog <= ~clog;            // ときどき、なかなか受け取らない (追い出しがたまったまま次が外れる)
    m_ready <= clog ? ($urandom_range(15) == 0) : ($urandom_range(3) != 0);
    if (rst) begin rbusy <= 0; m_rvalid <= 0; endreq <= 0; end
    else begin
      if (m_valid && m_ready) begin
        if (m_we) begin
          wbs <= wbs + 1;
          if (m_addr[39]) begin errors++; $display("ERROR vram write back %h", m_addr); end
          else if (mi(m_addr) >= 0) dram[mi(m_addr) / 16] <= m_wdata;
          else if (m_addr[39:15] != J) begin errors++; $display("ERROR write back to %h", m_addr); end
        end else begin
          fills <= fills + 1; if (m_addr[39]) vrs <= vrs + 1;
          if (m_addr[5:0] != 0 || rbusy) begin errors++; $display("ERROR line read %h busy %b", m_addr, rbusy); end
          if (mi(m_addr) >= 0 && (mi(m_addr) >= 6144 || mi(m_addr) < 4 * WORDS || (mi(m_addr) >= 4096 && mi(m_addr) < 6144))) begin
            rbusy <= 1; rk <= 0; ra <= mi(m_addr) / 16; burst <= 1'($urandom()); rdly <= $urandom_range(1) ? $urandom_range(6) : $urandom_range(60);
          end else endreq <= 1;
          if (mi(m_addr) >= 0 && mi(m_addr) < 6144) ifills <= ifills + 1;
        end
      end
      if (rbusy) begin
        if (m_rvalid && m_rpop) begin
          m_rvalid <= burst & (rk != 3); m_rdata <= dram[ra + rk + 1]; rk <= rk + 1; rdly <= $urandom_range(3);   // burst: 2段目のキャッシュのように、続けて返す
          if (rk == 3) rbusy <= 0;
        end else if (!m_rvalid) begin
          if (rdly != 0) rdly <= rdly - 1;
          else begin m_rvalid <= 1; m_rdata <= dram[ra + rk]; end
        end
      end
    end
  end
  // I/O への cas の相手。でたらめに待たせて返事をする。来る順番と、ロックが立っているかも照合する
  logic x_req, x_we, x_lock, x_ack = 0; logic [39:0] x_addr; logic [15:0] x_be; logic [127:0] x_wdata, x_rdata;
  logic [7:0] rx [0:8191], mx [0:8191];     // 相手の中身 / 参照モデル
  typedef struct packed { logic we, lock; logic [39:0] a; logic [15:0] be; logic [127:0] d; } xop_t;
  xop_t xoq [$];
  int lkc = 0;
  int xops = 0, casm = 0, casf = 0, casn = 0;
  function automatic int xi(logic [39:0] a); return int'({a[37], a[11:4], 4'd0}); endfunction
  always_comb begin
    x_rdata = {4{32'hdeadbeef}};
    if (x_req & x_ack) for (int b = 0; b < 16; b++) x_rdata[8*b +: 8] = rx[xi(x_addr) + b];
  end
  always @(posedge clk) begin
    x_ack <= ($urandom_range(3) == 0);
    lkc <= (rst || !x_lock || x_req) ? 0 : lkc + 1;                     // 頼みもないのに LOCK を握り続けていないか
    if (lkc == 20) begin errors++; if (errors < 8) $display("ERROR lock held without a request"); end
    if (!rst && x_req && x_ack) begin
      xops <= xops + 1;
      if (x_we) for (int b = 0; b < 16; b++) if (x_be[b]) rx[xi(x_addr) + b] <= x_wdata[8*b +: 8];
      if (xoq.size() == 0) begin if (!cut) begin errors++; if (errors < 8) $display("ERROR extra shared access %h", x_addr); end end
      else begin
        xop_t e;
        e = xoq.pop_front();
        if (x_we) for (int b = 0; b < 16; b++) if (!e.be[b]) e.d[8*b +: 8] = x_wdata[8*b +: 8];
        if ({x_we, x_lock, x_addr} !== {e.we, e.lock, e.a} || (x_we && {x_be, x_wdata} !== {e.be, e.d})) begin
          errors++; if (errors < 8) $display("ERROR shared access we %b lock %b %h %h %h / %h", x_we, x_lock, x_addr, x_be, x_wdata, e); end
      end
    end
  end
  int_core #(.SREG(SREG)) dut (.*);

  logic [127:0] q [0:63][$];
  logic [31:0]  p [0:WORDS-1];
  logic [31:0]  vec [0:511];               // 番地 4096 から: 例外の入口 32個 x 16命令
  logic [39:0]  m_epc [0:1];               // 参照モデルの特殊レジスタ (段0 の本体と、その同期例外だけ)
  logic [3:0]   m_prev [0:1];
  logic [4:0]   m_cause;
  logic [31:0]  m_insn;
  logic [3:0]   m_ctx;
  logic [127:0] r [0:63];
  logic [7:0]   m [0:98303];
  bit cold = 0;                            // 1: 行ごとに、キャッシュ上 / メモリだけ / 別の番地の行が居座る、を混ぜる
  logic [31:0]  pw [0:255];                // 表の後ろ (TAB + 1024 から) に置く語
  int taken = 0, nott = 0, loads = 0, stores = 0, alias_st = 0, fwds = 0, missok = 0, nmiss = 0, miss0 = 0, ndm = 0;
  int stl [0:2];
  bit watch = 0, cut = 0;
  int dcyc = 0;

  function automatic logic [127:0] alu(logic [2:0] op, logic [1:0] ew, logic [127:0] a, b);
    int w = 8 << ew;
    logic [127:0] y = 0, k = (128'd1 << w) - 128'd1, x;
    case (op)
      3'd2: return a & b;
      3'd3: return a | b;
      3'd4: return a ^ b;
      default: for (int i = 0; i < 128; i += w) begin
        x = (op == 3'd1) ? ((a >> i) & k) - ((b >> i) & k) : ((a >> i) & k) + ((b >> i) & k);
        y |= (x & k) << i;
      end
    endcase
    return y;
  endfunction

  function automatic logic [127:0] big(logic [7:0] f, logic [1:0] ew, logic [127:0] a, b, c);   // 0x10.. と 0x5x、0x6x
    int w = 8 << ew, n;
    logic [127:0] y = 0;
    logic [63:0] ua, ub, k;
    longint sa, sb, z, hi, lo;
    if (f == 8'h17) return (c & a) | (~c & b);
    if (f == 8'h18) begin
      for (int i = 0; i < 16; i++) if (b[8*i +: 8] < 8'h80) y[8*i +: 8] = a[8 * int'(b[8*i +: 4]) +: 8];
      return y;
    end
    if (f == 8'h19) begin
      for (int i = 0; i < 16; i++) if (b[8*i +: 8] < 8'h80) begin
        n = int'(b[8*i +: 5]);
        y[8*i +: 8] = (n < 16) ? c[8*n +: 8] : a[8*(n-16) +: 8];
      end
      return y;
    end
    if (f[7:4] == 6) return 128'({b, a} >> (8 * int'(f[3:0])));
    k = (ew == 3) ? '1 : (64'd1 << w) - 64'd1;
    for (int i = 0; i < 128; i += w) begin
      ua = 64'(a >> i) & k; ub = 64'(b >> i) & k;
      sa = ua[w-1] ? ua | ~k : ua; sb = ub[w-1] ? ub | ~k : ub;
      hi = 64'(k >> 1); lo = ~hi;
      z = 0;
      case (f)
        8'h10: z = (ua == ub) ? -1 : 0;
        8'h11: z = (sa > sb) ? -1 : 0;
        8'h12: z = (ua > ub) ? -1 : 0;
        8'h13: z = (sa < sb) ? sa : sb;
        8'h14: z = (sa > sb) ? sa : sb;
        8'h15: z = (ua < ub) ? ua : ub;
        8'h16: z = (ua > ub) ? ua : ub;
        8'h1a: z = 64'(a) & k;
        8'h1b: begin if (ua[w-1]) y[i / w] = 1; end
        8'h1c: begin for (int j = w - 1; j >= 0 && !ua[j]; j--) z++; end
        8'h1d: begin for (int j = 0; j < w && !ua[j]; j++) z++; end
        8'h50: begin z = sa + sb; z = (z > hi) ? hi : (z < lo) ? lo : z; end
        8'h51: begin z = ua + ub; z = (z > k) ? k : z; end
        8'h52: begin z = sa - sb; z = (z > hi) ? hi : (z < lo) ? lo : z; end
        8'h53: z = (ua > ub) ? ua - ub : 0;
        8'h54: z = (ua + ub + 1) / 2;
        default: ;
      endcase
      if (f != 8'h1b) y |= 128'(64'(z) & k) << i;
    end
    return y;
  endfunction
  function automatic logic [127:0] rep(logic signed [63:0] v, logic [1:0] ew);
    logic [127:0] y = 0;
    for (int i = 0; i < 128; i += (8 << ew)) y |= (128'(64'(v)) & ((128'd1 << (8 << ew)) - 128'd1)) << i;
    return y;
  endfunction
  function automatic logic [127:0] extf(bit sg, logic [1:0] z, ew, logic [127:0] a);
    logic [127:0] y = 0;
    for (int i = 0; i < 128; i += (8 << ew)) for (int j = 0; j < (8 << ew); j++)
      y[i+j] = (j < (8 << z)) ? a[i+j] : sg & a[i + (8 << z) - 1];
    return y;
  endfunction
  function automatic logic [127:0] shf(logic [1:0] kind, logic [1:0] ew, logic [127:0] a, int cnt);
    int w = 8 << ew;
    logic [127:0] y = 0;
    logic [63:0] e, k;
    k = (ew == 3) ? '1 : (64'd1 << w) - 64'd1;
    cnt = cnt % w;
    for (int i = 0; i < 128; i += w) begin
      e = 64'(a >> i) & k;
      if (kind == 1) e = e << cnt;
      else if (kind == 2) e = e >> cnt;
      else begin if (e[w-1]) e |= ~k; e = 64'($signed(e) >>> cnt); end
      y |= 128'(e & k) << i;
    end
    return y;
  endfunction
  function automatic logic [127:0] mulf(logic [1:0] f, logic [1:0] ew, logic [127:0] a, b);   // 1:下 2:上(符号なし) 3:上(符号つき)
    int w = 8 << ew;
    logic [127:0] y = 0, ea, eb, k;
    k = (128'd1 << w) - 128'd1;
    for (int i = 0; i < 128; i += w) begin
      ea = (a >> i) & k; eb = (b >> i) & k;
      if (f == 3 && ea[w-1]) ea |= ~k;
      if (f == 3 && eb[w-1]) eb |= ~k;
      ea = ea * eb;
      if (f != 1) ea = ea >> w;
      y |= (ea & k) << i;
    end
    return y;
  endfunction
  function automatic logic [127:0] divf(logic [2:0] f, logic [1:0] ew, logic [127:0] a, b);
    int w = 8 << ew;
    logic [63:0] k, ea, eb, y;
    bit sg = (f == 2) || (f == 4);
    k = (ew == 3) ? '1 : (64'd1 << w) - 64'd1;
    ea = a[63:0] & k; eb = b[63:0] & k;
    if (sg && ea[w-1]) ea |= ~k;
    if (sg && eb[w-1]) eb |= ~k;
    if (eb == 0) y = (f <= 2) ? '1 : ea;
    else if (sg && eb == '1) y = (f == 2) ? -ea : 64'd0;       // 最小の数 / -1 も、折り返してそのまま
    else case (f)
      1:       y = ea / eb;
      2:       y = $signed(ea) / $signed(eb);
      3:       y = ea % eb;
      default: y = $signed(ea) % $signed(eb);
    endcase
    return 128'(y & k);
  endfunction
  int mis = 0, exts = 0, seen [0:271];
  int fseen [0:511];                         // {f64 か, 番号}
  int divs = 0, shs = 0, muls = 0, calls = 0, rets = 0;
  int iowc = 0, iorc = 0;
  int dvc0 = 0, dvc1 = 0;                  // 割り算がEXにいた時刻、r51 を書く足し算がEXにいた時刻
  int ldc [int], nld = 0, stc = 0, bigs = 0, msts = 0, dirty = 0;    // ロードがEXにいた時刻の列、最後のストアの時刻

  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (watch && !rst && dut.pl[0] && !dut.redir) begin ldc[nld] = cyc; nld++; end
    if (io_we) iowc = cyc;
    if (io_re) iorc = cyc;
    if (dut.u_new && !dut.redir) dvc0 = cyc;
    if (dut.e_valid && dut.e_rd == 6'd51) dvc1 = cyc;
    if (watch && !rst && dut.ps[0] && !dut.redir) stc = cyc;
    // 割り込み: でたらめな時に要求を立て、受けられたら下ろす。立っている段より高い要求が重なると多重になる
    if (o_irq_ack) begin
      i_irq[o_irq_n] <= 1'b0;
      if (watch && !rst) begin acks <= acks + 1; if (dut.s_prev[{o_irq_n, 1'b0}][3:1] != 0) nests <= nests + 1; end
    end else if (irq_on && !rst && $urandom_range(40) == 0) i_irq[$urandom_range(7, 1)] <= 1'b1;
    if (!rst && dut.x_c && dut.e_irq && dut.e_num[2:0] <= dut.ctx[3:1]) begin errors++; $display("ERROR irq %0d at ctx %h", dut.e_num, dut.ctx); end
    if (watch && !rst && o_valid && o_rd == 6'd52 && o_data != 0) icnt <= icnt + 1;
    if (watch && !rst && o_valid && o_rd == 6'd53 && (o_data != 0 && (o_data < 9 || o_data > 15))) begin errors++; $display("ERROR irq cause %h", o_data); end
    if (rst) ior <= 0;
    else if (io_re) begin io_rdata <= iov(io_raddr, ior); ior <= ior + 1; iors <= iors + 1; end
    else io_rdata <= {$urandom(), $urandom()};
    if (!rst && dut.c_vst) vqs <= vqs + 1;
    if (!rst && io_we && io_addr[39:38] == 2'b11) begin
      iow_t e;
      vws <= vws + 1;
      if (mi(io_addr) < 0) begin errors++; $display("ERROR vram address %h", io_addr); end
      else begin
        for (int b = 0; b < 16; b++) if (io_be[b]) dram[mi(io_addr) / 16][8*b +: 8] <= io_data[8*b +: 8];
        if (voq[io_addr[14:6]].size() == 0) begin if (!cut) begin errors++; if (errors < 8) $display("ERROR extra vram write %h", io_addr); end end
        else begin
          e = voq[io_addr[14:6]].pop_front();
          for (int b = 0; b < 16; b++) if (!e.be[b]) e.d[8*b +: 8] = io_data[8*b +: 8];
          if ({io_addr, io_be, io_data} !== e) begin errors++; if (errors < 8) $display("ERROR vram write %h %h %h / %h", io_addr, io_be, io_data, e); end
        end
      end
    end else if (watch && !rst && io_we) begin
      iow_t e;
      iows <= iows + 1;
      if (ioq.size() == 0) begin if (!cut) begin errors++; if (errors < 8) $display("ERROR extra io write %h", io_addr); end end
      else begin
        e = ioq.pop_front();
        for (int b = 0; b < 16; b++) if (!e.be[b]) e.d[8*b +: 8] = io_data[8*b +: 8];
        if ({io_addr, io_be, io_data} !== e) begin errors++; if (errors < 8) $display("ERROR io write %h %h %h / %h", io_addr, io_be, io_data, e); end
      end
    end
    if (watch && !rst) begin
      if (o_valid && (o_rd < 52 || o_rd > 54)) begin
        last <= cyc; gap <= cyc - last;
        if (q[o_rd].size() != 0) begin
          logic [127:0] e;
          e = q[o_rd].pop_front(); got <= got + 1;
          if (o_data !== e) begin
            errors++;
            if (errors < 8) $display("ERROR result %0d rd %0d %h / %h", got, o_rd, o_data, e);
          end
        end else if (got < want && !(cut && want - got <= 10)) begin   // 打ち切った先の命令は、残りの (最大10サイクルの) 結果を追い越せる
          errors++; if (errors < 8) $display("ERROR extra write rd %0d (cut %0d, %0d left)", o_rd, cut, want - got); end
      end
      if (o_imiss) nmiss <= nmiss + 1;
      if (o_dmiss) ndm <= ndm + 1;
      if (dut.fs != 0 && dut.pl[2]) fwds <= fwds + 1;
      if (dut.stall && !dut.redir) dcyc <= dcyc + 1;
    end
  end

  function automatic logic [31:0] R(logic [7:0] f, logic [1:0] ew, logic [5:0] rd, ra, rb);
    return {4'd0, ew, rd, ra, rb, f};
  endfunction
  function automatic logic [31:0] ai(logic [2:0] op, logic [5:0] rd, ra, int imm);   // op 0:add 2:and 3:or 4:xor
    return {(op == 0) ? 4'd8 : 4'd8 + 4'(op), 2'd3, rd, ra, 14'(imm)};
  endfunction
  function automatic logic [31:0] me(bit st, logic [2:0] sz, bit sx, logic [5:0] rd, ra, int imm);
    return {3'b010, st, sz[2] ? 2'd0 : sz[1:0], rd, ra, sz[2], sx & !st & (sz < 3), 12'(imm)};
  endfunction
  function automatic logic [31:0] ms(logic [5:0] rd, ra, rb, int row);   // 透過ストア
    return {4'd3, 2'd0, rd, ra, rb, 8'(row)};
  endfunction
  function automatic logic [31:0] cs(bit d64, logic [5:0] rd, rb, ra); return {4'd3, 1'b1, d64, rd, ra, rb, 8'd0}; endfunction
  function automatic logic [31:0] bra(bit nz, logic [1:0] ew, logic [5:0] ra, int d);
    logic [19:0] x = 20'(d);
    return {3'b011, nz, ew, x[19:14], ra, x[13:0]};
  endfunction
  function automatic logic [31:0] jc(bit link, logic [5:0] rd, int d); return {4'd15, 1'b0, link, link ? rd : 6'd0, 20'(d)}; endfunction
  function automatic logic [31:0] jrr(bit link, logic [5:0] rd, ra, int d); return {4'd15, 1'b1, link, link ? rd : 6'd0, ra, 2'd0, 12'(d)}; endfunction
  function automatic logic [31:0] sy(logic [2:0] f, logic [5:0] rd, ra, int n);   // 1:trap 2:rte 3:mfs 4:mts
    return {4'd2, 2'd0, rd, ra, 2'd0, 4'(n), 5'd0, f};
  endfunction
  // 命令として正しいか。docs/isa.md から手で書いたもの (コアの分類は isa/isa.py が作る)
  function automatic bit legal(logic [31:0] i);
    logic [1:0] w = i[27:26];
    bit rb0 = (i[13:8] == 0), rd0 = (i[25:20] == 0), ra0 = (i[19:14] == 0);
    case (i[31:28])
      0: begin
        logic [7:0] f = i[7:0];
        if (f == 8'h01 || f == 8'h02 || (f >= 8'h10 && f <= 8'h16) || (f >= 8'h21 && f <= 8'h23) || (f >= 8'h40 && f <= 8'h43)) return 1;
        if ((f >= 8'h04 && f <= 8'h07) || (f >= 8'h17 && f <= 8'h19) || (f >= 8'h60 && f <= 8'h6f)) return w == 0;
        if (f >= 8'h1a && f <= 8'h1d) return rb0;
        if (f >= 8'h30 && f <= 8'h32) return w != 0;
        if (f >= 8'h50 && f <= 8'h54) return w < 2;
        return 0;
      end
      1: begin
        logic [7:0] f = i[7:0];
        if (w < 2) return 0;
        if (f == 8'h24) return rb0 && w == 3;
        if (f == 8'h25 || f == 8'h30 || f == 8'h31) return rb0 && w == 2;
        if ((f >= 1 && f <= 6) || (f >= 8'h10 && f <= 8'h14) || f == 8'h40) return 1;
        return rb0 && (f == 8 || f == 9 || (f >= 8'h20 && f <= 8'h23) || (f >= 8'h28 && f <= 8'h2b) || f == 8'h41);
      end
      2: case (i[7:0])
           1: return w == 0 && rd0 && ra0 && i[13:12] == 0;
           2: return w == 0 && rd0 && ra0 && rb0;
           3: return w == 0 && ra0 && i[13:11] == 0;
           4: return w == 0 && rd0 && i[13:11] == 0;
           default: return 0;
         endcase
      3: return w == 0 || (w[1] && i[7:0] == 0);
      4: return i[13:12] == 0 || (i[13:12] == 1 && w != 3) || (i[13:12] == 2 && w == 0);
      5: return i[13:12] == 0 || (i[13:12] == 2 && w == 0);
      6, 7, 8, 10, 11, 12, 13: return 1;
      9: return (i[13:12] != 0) ? i[11:6] == 0 : (i[11:6] == 0 && i[2:0] == 0 && i[4:3] < w);
      14: return w < 2;
      15: return (w[1] ? i[13:12] == 0 : 1) && (w[0] || rd0 || (w == 0 && i[25:20] inside {1, 2} && i[19:0] == 1));
      default: return 0;
    endcase
  endfunction
  task automatic vectors();
    for (int k = 0; k < 512; k++) vec[k] = '0;
    // 1: 未実装命令。原因、命令語、番地を読み、次の命令へ戻る
    vec[16+0] = sy(3, 6'd50, 0, 5);
    vec[16+1] = sy(3, 6'd49, 0, 2);
    vec[16+2] = ai(3'd0, 6'd49, 6'd49, 4);
    vec[16+3] = sy(3, 6'd51, 0, 4);
    vec[16+4] = sy(4, 0, 6'd49, 2);          // 書いてすぐ戻る
    vec[16+5] = sy(2, 0, 0, 0);
    for (int n = 1; n < 8; n++) begin        // 割り込み
      vec[16*(8+n)+0] = ai(3'd0, 6'd52, 6'd52, 1);
      vec[16*(8+n)+1] = sy(3, 6'd53, 0, 4);
      vec[16*(8+n)+2] = R(8'h30, 3, 6'd54, 6'd52, 6'd53);
      vec[16*(8+n)+3] = ai(3'd0, 6'd54, 6'd54, 1);
      vec[16*(8+n)+4] = sy(2, 0, 0, 0);
    end
    for (int n = 0; n < 16; n++) begin       // trap
      vec[16*(16+n)+0] = ai(3'd0, 6'd48, 6'd48, n + 1);
      vec[16*(16+n)+1] = sy(3, 6'd51, 0, 4);
      vec[16*(16+n)+2] = sy(3, 6'd50, 0, 1);
      vec[16*(16+n)+3] = sy(3, 6'd49, 0, 3);
      vec[16*(16+n)+4] = ai(3'd2, 6'd50, 6'd50, 1);          // = 1 (今の CTX)
      vec[16*(16+n)+5] = ai(3'd0, 6'd51, 6'd50, 14);
      vec[16*(16+n)+6] = sy(4, 0, 6'd51, 1);                 // 段7へ上げて割り込みを止め、すぐ読む
      vec[16*(16+n)+7] = sy(3, 6'd51, 0, 1);
      vec[16*(16+n)+8] = sy(4, 0, 6'd50, 1);                 // 元へ
      vec[16*(16+n)+9] = sy(2, 0, 0, 0);
    end
  endtask

  int fd = 0;
  task automatic run(int limit);
    int pc = 0, n = 0, sz, a15, own = 3, lc [0:511];
    logic [15:0] wm;
    bit miss = 0;
    int pc0, want0;
    logic [3:0] ctx0;
    logic [127:0] x16;
    logic [31:0] i;
    logic [127:0] v;
    logic [39:0] a;
    @(negedge clk) rst = 1;
    watch = 0; want = 0;
    for (int k = 0; k < 64; k++) q[k].delete();
    @(negedge clk) got = 0;
    for (int l = 0; l < 512; l++) lc[l] = !cold ? 0 : ($urandom_range(3) == 0) ? 1 : ($urandom_range(3) == 0) ? 2 : 0;
    for (int k = 0; k < WORDS; k++) begin
      @(negedge clk);
      fi_we = 1; f_addr = {(lc[k/16] == 0) ? 25'd0 : J, 15'(4 * k)}; f_data = 128'((lc[k/16] == 0) ? p[k] : $urandom());
    end
    for (int k = 0; k < 512; k++) begin
      @(negedge clk);
      fi_we = 1; f_addr = {(lc[64+k/16] == 0) ? 25'd0 : J, 15'(4096 + 4 * k)}; f_data = 128'((lc[64+k/16] == 0) ? vec[k] : $urandom());
    end
    @(negedge clk) fi_we = 0;
    ioq.delete(); m_ior = 0; xoq.delete();
    for (int k = 0; k < 8192; k++) begin rx[k] = 8'(k * 37 + 11); mx[k] = 8'(k * 37 + 11); end
    for (int k = 0; k < 512; k++) voq[k].delete();
    m_ctx = 4'b1110; acks = 0; icnt = 0; i_irq = 0;
    // メモリ: キャッシュに新しい値がある行は、でたらめ (書き戻さずに読んだら分かる)
    for (int k = 0; k < 98304; k++) m[k] = 8'($urandom());
    for (int k = 0; k < WORDS; k++) {m[4*k+3], m[4*k+2], m[4*k+1], m[4*k]} = p[k];
    for (int k = 0; k < 512; k++) {m[4096+4*k+3], m[4096+4*k+2], m[4096+4*k+1], m[4096+4*k]} = vec[k];
    for (int k = 0; k < 128; k++) {m[TAB+8*k+7], m[TAB+8*k+6], m[TAB+8*k+5], m[TAB+8*k+4], m[TAB+8*k+3], m[TAB+8*k+2], m[TAB+8*k+1], m[TAB+8*k]}
      = {24'd0, T, 15'(16384 + 16 * $urandom_range(7))};
    for (int k = 0; k < 256; k++) {m[TAB+1024+4*k+3], m[TAB+1024+4*k+2], m[TAB+1024+4*k+1], m[TAB+1024+4*k]} = pw[k];
    for (int k = 0; k < 6144; k++) for (int b = 0; b < 16; b++) dram[k][8*b +: 8] = m[16*k+b];
    // データキャッシュ: 行ごとに、どの番地の行が載っているか
    for (int k = 0; k < 32768; k += 16) begin
      @(negedge clk);
      if (k % 64 == 0) begin
        if (k < 6144) own = (lc[k/64] == 2) ? 0 : 3;                 // 命令の行が、書いたままデータキャッシュにある
        else if (k >= TAB && k < TAB + 2048) own = (cold && $urandom_range(3) == 0) ? 3 : 0;
        else if (k >= 12288 && k < 20480) own = (cold && $urandom_range(1) == 0) ? $urandom_range(3, 1) : 1;
        else own = 3;
        if (vr && own == 2) own = 3;                                 // VRAM の行は、書いた行としては載らない
      end
      fd_we = 1; f_addr = {(own == 0) ? 25'd0 : (own == 1) ? T : (own == 2) ? T + 25'd1 : J, 15'(k)};
      f_data = {$urandom(), $urandom(), $urandom(), $urandom()};
      if (own != 3) begin
        for (int b = 0; b < 16; b++) f_data[8*b +: 8] = m[own*32768+k+b];
        dram[(own*32768+k)/16] = {$urandom(), $urandom(), $urandom(), $urandom()};
      end
    end
    @(negedge clk) fd_we = 0;
    repeat (3) @(negedge clk);
    if (fd != 0) begin
      for (int k = 0; k < 64; k++) $fwrite(fd, "R %0h %h\n", k, r[k]);
      for (int k = 0; k < 6144; k++) begin for (int b = 0; b < 16; b++) x16[8*b +: 8] = m[16*k+b]; $fwrite(fd, "M %0h %h\n", k, x16); end
    end
    while (n < limit && !miss) begin
      pc0 = pc; want0 = want; ctx0 = m_ctx;
      if (pc < 0 || (pc >= WORDS && pc < 1024) || pc >= 1536) begin miss = 1; break; end
      i = (pc >= 1024) ? vec[pc - 1024] : p[pc]; n++;
      if (legal(i)) seen[i[31:28] == 0 ? int'(i[7:0]) : 256 + int'(i[31:28])]++;
      if (!legal(i)) begin
        m_epc[1] = 40'(4 * pc); m_prev[1] = m_ctx; m_cause = 1; m_insn = i; m_ctx[0] = 1; pc = 1024 + 16; unds++;
      end else if (i[31:28] == 2) begin
        case (i[2:0])
          1: begin m_epc[1] = 40'(4 * (pc + 1)); m_prev[1] = m_ctx; m_cause = {1'b1, i[11:8]}; m_insn = i; m_ctx[0] = 1; pc = 1024 + 16 * (16 + int'(i[11:8])); traps++; end
          2: begin pc = int'(m_epc[m_ctx[0]][39:2]); m_ctx = m_prev[m_ctx[0]]; end
          3: begin
            case (i[10:8])
              0: v = 4096;
              1: v = 128'(m_ctx);
              2: v = 128'(m_epc[m_ctx[0]]);
              3: v = 128'(m_prev[m_ctx[0]]);
              4: v = 128'(m_cause);
              default: v = 128'(m_insn);
            endcase
            r[i[25:20]] = v; q[i[25:20]].push_back(v); want++; pc++;
          end
          default: begin
            if (i[10:8] == 1) m_ctx = r[i[19:14]][3:0];
            if (i[10:8] == 2) m_epc[m_ctx[0]] = {r[i[19:14]][39:2], 2'b00};
            pc++;
          end
        endcase
      end else if (i[31:28] == 3 && i[27]) begin            // cas
        bit ok;
        logic [127:0] nv;
        iow_t e;
        sz = i[26] ? 8 : 4; a = r[i[19:14]][39:0];
        if (a % sz != 0) begin mis++; a -= a % sz; end
        a15 = mi(a); v = 0; nv = r[i[25:20]];
        for (int b = 0; b < sz; b++) v[8*b +: 8] = (a[39:38] == 2) ? mx[xi(a) + int'(a[3:0]) + b] : m[a15+b];
        ok = (v == (r[i[13:8]] & ((128'd1 << (8 * sz)) - 1)));
        e = '0; e.a = a;
        for (int b = 0; b < 16; b++) e.d[8*b +: 8] = nv[8 * (b % sz) +: 8];
        for (int b = 0; b < sz; b++) e.be[a[3:0]+b] = 1;
        if (a[39:38] == 2) begin
          xop_t o;
          o = '0; o.lock = 1; o.a = a; xoq.push_back(o);
          if (ok) begin o.we = 1; o.be = e.be; o.d = e.d; xoq.push_back(o); end
        end
        if (ok) for (int b = 0; b < sz; b++) begin if (a[39:38] == 2) mx[xi(a) + int'(a[3:0]) + b] = nv[8*b +: 8]; else m[a15+b] = nv[8*b +: 8]; end
        if (ok && a[39:38] == 3) begin voq[a[14:6]].push_back(e); if (fd != 0) $fwrite(fd, "W %h %h %h\n", e.a, e.be, e.d); end
        if (ok && a15 >= 0 && a15 < 4 * WORDS) begin errors++; $display("ERROR tb: cas on code"); end
        if (ok) casm++; else casf++;
        if (ok && a[39:38] == 0) casn++;
        r[i[25:20]] = v; q[i[25:20]].push_back(v); want++; pc++;
      end else if (i[31:28] inside {3, 4, 5}) begin
        bit st, mst;
        mst = (i[31:28] == 3); st = (i[31:28] != 4);
        wm = '1;
        a = r[i[19:14]][39:0] + {{28{i[11]}}, i[11:0]};
        if (mst) begin
          a = r[i[19:14]][39:0] + {{28{i[7]}}, i[7:0], 4'd0};
          for (int b = 0; b < 16; b++) wm[b] = r[i[13:8]][8*b+7];
          msts++;
        end
        sz = (mst || i[13]) ? 16 : (1 << i[27:26]);
        if (a % sz != 0) begin mis++; a -= a % sz; end
        a15 = mi(a);
        if (a[39] && st) begin                                // I/O と VRAM
          iow_t e;
          e = '0; e.a = a;
          for (int b = 0; b < sz; b++) begin e.be[a[3:0]+b] = wm[b]; e.d[8*(a[3:0]+b) +: 8] = r[i[25:20]][8*b +: 8]; end
          if (a[38]) begin
            voq[a[14:6]].push_back(e); alias_st++; stores++;
            if (a15 < 0) begin errors++; $display("ERROR tb: vram address %h", a); end
            else for (int b = 0; b < sz; b++) if (wm[b]) m[a15+b] = r[i[25:20]][8*b +: 8];
          end else ioq.push_back(e);
          if (fd != 0) $fwrite(fd, "W %h %h %h\n", e.a, e.be, e.d);
        end else if (a[39] && !a[38]) begin
          v = 128'(iov(a, m_ior)); m_ior++;
          r[i[25:20]] = v; q[i[25:20]].push_back(v); want++;
        end else if (a15 < 0) begin errors++; $display("ERROR tb: address %h pc %0d", a, pc);
        end else if (st) begin
          stores++; if (a15 >= 65536) alias_st++;
          for (int b = 0; b < sz; b++) if (wm[b]) m[a15+b] = r[i[25:20]][8*b +: 8];
          if (a15 < 4 * WORDS) p[a15/4] = {m[a15/4*4+3], m[a15/4*4+2], m[a15/4*4+1], m[a15/4*4]};   // 自己書き換え
        end else begin
          v = 0;
          for (int b = 0; b < sz; b++) v[8*b +: 8] = m[a15+b];
          if (i[12] && sz < 8) for (int b = 8*sz; b < 64; b++) v[b] = v[8*sz-1];
          r[i[25:20]] = v; q[i[25:20]].push_back(v); want++; loads++;
        end
        pc++;
      end else if (i[31:28] == 15) begin      // 跳ぶ
        v = 128'(4 * (pc + 1));
        if (i[27]) begin a = r[i[19:14]][39:0] + {{28{i[11]}}, i[11:0]}; pc = int'($signed(a[39:2])); rets++; end
        else begin pc += int'($signed(i[19:0])); calls++; end
        if (i[26]) begin r[i[25:20]] = v; q[i[25:20]].push_back(v); want++; end
      end else if (i[31:28] inside {6, 7}) begin
        v = r[i[19:14]] & ((128'd1 << (8 << i[27:26])) - 128'd1);   // 見る幅だけ残す
        if ((r[i[19:14]][63:0] != 0) && v == 0) dirty++;
        if ((v == 0) != i[28]) begin pc += int'($signed({i[25:20], i[13:0]})); taken++; end
        else begin pc++; nott++; end
      end else begin
        logic [127:0] x, y, im;
        logic [1:0] ew;
        x = r[i[19:14]]; y = r[i[13:8]]; ew = i[27:26];
        im = rep(64'($signed(i[13:0])), ew);
        case (i[31:28])
          0: case (i[7:4])
               0: case (i[3:0])
                    1: v = alu(0, ew, x, y);
                    2: v = alu(1, ew, x, y);
                    4: v = x & y;
                    5: v = x | y;
                    6: v = x ^ y;
                    default: v = x & ~y;
                  endcase
               2: begin v = shf(i[1:0], ew, x, int'(y[5:0])); shs++; end
               3: begin v = mulf(i[1:0] + 2'd1, ew, x, y); muls++; end
               4: begin v = divf(3'(i[1:0]) + 3'd1, ew, x, y); divs++; end
               default: begin v = big(i[7:0], ew, x, y, r[i[25:20]]); bigs++; end
             endcase
          1: begin
            logic [127:0] z3;
            z3 = r[i[25:20]]; v = 0;
            if (i[7:0] == 8'h24) for (int l = 0; l < 2; l++) v[64*l +: 64] = fprefd(36, 64'(x[32*l +: 32]), 0, 0);
            else if (i[7:0] == 8'h25) for (int l = 0; l < 2; l++) v[32*l +: 32] = 32'(fprefd(37, x[64*l +: 64], 0, 0));
            else if (ew == 3) for (int l = 0; l < ((i[7:1] == 7'h20) ? 1 : 2); l++) v[64*l +: 64] = fprefd(int'(i[7:0]), x[64*l +: 64], y[64*l +: 64], z3[64*l +: 64]);
            else for (int l = 0; l < ((i[7:1] == 7'h20) ? 1 : 4); l++) v[32*l +: 32] = fpref(int'(i[7:0]), x[32*l +: 32], y[32*l +: 32], z3[32*l +: 32]);
            fseen[{i[26], i[7:0]}]++;
          end
          8: v = alu(0, ew, x, im);
          9: begin v = (i[13:12] == 0) ? extf(i[5], i[4:3], ew, x) : shf(i[13:12], ew, x, int'(i[5:0])); shs++; if (i[13:12] == 0) exts++; end
          10: v = x & im;
          11: v = x | im;
          12: v = x ^ im;
          13: v = rep(64'($signed(i[19:0])), ew);
          14: v = i[26] ? {88'd0, 40'(4 * (pc + $signed(i[19:0])))} : {2{64'($signed({i[19:0], 12'd0}))}};
          default: ;
        endcase
        r[i[25:20]] = v; q[i[25:20]].push_back(v); want++; pc++;
      end
      if (fd != 0) $fwrite(fd, "T %h %h %h %h %h\n", 40'(4 * pc0), ctx0, i, (want != want0) ? {2'd0, i[25:20]} : 8'hff, (want != want0) ? r[i[25:20]] : 128'd0);
    end
    if (fd != 0) begin
      for (int k = 0; k < 6144; k++) begin for (int b = 0; b < 16; b++) x16[8*b +: 8] = m[16*k+b]; $fwrite(fd, "F %0h %h\n", k, x16); end
      $fwrite(fd, "E\n");
    end
    for (int k = 52; k < 55; k++) begin want -= q[k].size(); q[k].delete(); end   // ハンドラ専用は照合しない
    cut = !miss;
    @(negedge clk) rst = 0; watch = 1; miss0 = nmiss;
    for (int c = 0; c < limit * 300 + 3000 && (got < want || (miss && !endreq)); c++) @(negedge clk);
    if (got < want) begin errors++; $display("ERROR: %0d results missing", want - got); end
    if (!cut && xoq.size() != 0) begin errors++; $display("ERROR: %0d shared accesses missing", xoq.size()); end
    if (!cut && ioq.size() != 0 && !miss) begin errors++; $display("ERROR: %0d io writes missing", ioq.size()); end
    if (miss) begin if (endreq) missok++; else begin errors++; $display("ERROR: no imiss"); end end
    vleft = 0;
    for (int k = 0; k < 512; k++) vleft += voq[k].size();
    if (!cut && vleft != 0) begin errors++; $display("ERROR: %0d vram writes missing", vleft); end
    checked += got;
    // 割り込みを受けた数 = ハンドラが数えた数 (最後のぶんは、まだ途中かもしれない)
    if (icnt > acks || icnt < acks - 7) begin errors++; $display("ERROR: irq %0d taken, %0d counted", acks, icnt); end
    irqs += icnt;
  endtask

  // 全レジスタを0にしてから、固定のポインタを作る (加算の桁を作るため、表の先のデータではなく倍加で作る)
  int np;
  bit lowlevel = 0;                         // 前置きで割り込みを許すか
  int emx = 0;                              // 直前の抽選 (不定値を作ったときに見る)
  task automatic emit(logic [31:0] i);
    if ($isunknown(i)) begin errors++; if (errors < 8) $display("ERROR tb: unknown instruction %b, x = %0d", i, emx); end
    p[np] = i; np++;
  endtask
  function automatic logic [31:0] bigi(logic [5:0] rd, ra, rb);        // 一口命令をどれか1つ
    logic [31:0] i;
    logic [5:0] c = 6'($urandom_range(23));
    i = R(c < 14 ? 8'h10 + 8'(c) : c < 19 ? 8'h50 + 8'(c - 14) : {4'h6, 4'($urandom())}, 2'($urandom()), rd, ra, rb);
    if (!legal(i)) i[27:26] = i[27:26] & 2'd1;
    if (!legal(i)) i[27:26] = 0;
    if (!legal(i)) i[13:8] = 0;
    return i;
  endfunction
  function automatic logic [31:0] flt(logic [5:0] rd, ra, rb);         // 小数の命令をどれか1つ
    logic [31:0] i;
    do begin i = {4'd1, 1'b1, 1'($urandom()), rd, ra, rb, 8'($urandom_range(8'h41))}; if (!legal(i)) i[13:8] = 0; end while (!legal(i));
    return i;
  endfunction
  task automatic prologue();
    np = 0;
    for (int k = 0; k < 64; k++) emit(ai(3'd2, 6'(k), 6'(k), 0));
    emit(ai(3'd0, 6'd50, 6'd50, 4096));
    emit(sy(4, 0, 6'd50, 0));                // VBR
    emit(ai(3'd2, 6'd0, 6'd0, 0));           // 途中から飛び込まれても、書く値は必ず0
    if (lowlevel) emit(sy(4, 0, 6'd0, 1));   // CTX = 0: ここから割り込みを受ける
    else emit(ai(3'd2, 6'd50, 6'd50, 0));
    // r55 = I/O の番地 (キャッシュの T 領域と同じ行になる値)
    emit(ai(3'd2, 6'd63, 6'd63, 0)); emit(ai(3'd0, 6'd63, 6'd63, 5)); emit({4'd9, 2'd3, 6'd63, 6'd63, 2'd1, 6'd0, 6'd37});   // r63 = I/O の別の所
    emit(ai(3'd0, 6'd55, 6'd55, 1)); emit({4'd9, 2'd3, 6'd55, 6'd55, 2'd1, 6'd0, 6'd39});
    // r56 = 表の先頭のポインタ (T領域の 16384..)、r57 = 同じ所の別の書き方、r58 = 番地 +32768 (同じ行、違うタグ)
    emit(ai(3'd0, 6'd59, 6'd59, 8191)); emit(ai(3'd0, 6'd59, 6'd59, 1));      // r59 = TAB
    emit(me(0, 3, 0, 6'd56, 6'd59, 0));
    emit(ai(3'd0, 6'd57, 6'd56, 16));
    if (vr) begin                            // r58 = VRAM (T との差を表の後ろから読む)
      {pw[255], pw[254]} = 64'({V - T, 15'd0});
      emit(me(0, 3, 0, 6'd58, 6'd59, 1024 + 8 * 127));
      emit(R(8'h01, 3, 6'd58, 6'd58, 6'd56));
      for (int k = 0; k < 3; k++) emit(ai(3'd2, 6'd0, 6'd0, 0));
    end else begin
      emit(ai(3'd0, 6'd58, 6'd56, 8191));
      emit(ai(3'd0, 6'd58, 6'd58, 8191));
      emit(ai(3'd0, 6'd58, 6'd58, 8191));
      emit(ai(3'd0, 6'd58, 6'd58, 8191));
      emit(ai(3'd0, 6'd58, 6'd58, 4));
    end
    emit(me(0, 3, 0, 6'd60, 6'd59, 8));
    emit(me(0, 3, 0, 6'd61, 6'd59, 16));
    emit(ai(3'd0, 6'd46, 6'd56, 4));         // r46 = cas の番地 (はじめの1回は、足し算が飛ばされるかもしれない)
    for (int k = 0; k < 32; k++) emit(me(0, 4, 0, 6'(k), 6'd56, 16 * k));
  endtask

  initial begin
    logic [5:0] k, rd, rs, b;
    logic [2:0] sz;
    logic [31:0] w;
    int d, x, j0, dt [0:1];
    bit io;
`ifdef VERILATOR                            // 種の与え方が、道具ごとに片方しか使えない
    void'($urandom(SEED));
`else
    process::self().srandom(SEED);
`endif
    for (int i = 0; i < 64; i++) r[i] = 0;
    for (int j = 0; j < 272; j++) seen[j] = 0;
    for (int j = 0; j < 512; j++) fseen[j] = 0;
    // 分類の表 (自動生成) と、手で書いた legal が同じか
    for (int j = 0; j < DECN; j++) begin
      w = $urandom();
      if (j % 2 == 0) w &= $urandom();                   // 0 の多い語も
      if (j % 8 == 0) w &= 32'hfc00_00ff | $urandom();
      if (j % 16 == 0) w[13:3] = 0;
      if (j % 32 == 2) w[25:14] = 0;
      if (legal(w) != (dec_pkg::f_pre(w) != 0)) begin errors++; if (errors < 8) $display("ERROR decode %h", w); end
    end
    if (DUMP != "") fd = $fopen(DUMP, "w");
    vectors();
    // 遅れの確認: 分岐の損
    prologue();
    while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
    p[np-WORDS+200] = bra(0, 3, 6'd0, 10);
    p[210] = ai(3'd2, 6'd0, 6'd0, 0);
    run(201 - 0 + 1);                       // 最後の結果は分岐先の1命令
    if (gap - 2 != 4) begin errors++; $display("ERROR: branch penalty %0d", gap - 2); end
    // 後ろ向きの分岐は成立と見る: 当たれば損1、外れれば4。行き先の決まった j / call も1
    for (int e = 0; e < 5; e++) begin
      prologue();
      while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
      p[250] = jc(0, 0, 49);
      p[300] = (e == 0) ? bra(0, 3, 6'd0, -100) : (e == 1) ? bra(1, 3, 6'd0, -100) : (e == 2) ? jc(0, 0, 40) : (e == 3) ? jc(1, 6'd7, -99) : bra(0, 3, 6'd0, 20);
      run(251 + 3);                                                // 299、300 (分岐)、その先の1命令。call は自分も結果を書く
      d = gap - ((e == 3) ? 1 : 2);
      if (d != ((e == 1 || e == 4) ? 4 : 1)) begin errors++; $display("ERROR: branch case %0d penalty %0d", e, d); end
    end
    // 遅れの確認: ロードと、それを使うALUの連なり (1組 = 3 + 1 サイクル)
    prologue();
    while (np < 200) emit(ai(3'd2, 6'd0, 6'd0, 0));
    while (np < WORDS) begin
      emit(me(0, 3, 0, 6'd1, 6'd56, 0));
      emit(ai(3'd0, 6'd1, 6'd1, 1));
    end
    dcyc = 0;
    run(400);
    if (gap != 1 && gap != 4) begin errors++; $display("ERROR: load-use gap %0d", gap); end
    // 見本: 16x16 の透過スプライト (色0が透明、キャッシュ上)。ロード、比較、透過ストアを16行ずつ
    prologue();
    for (int j = 0; j < 16; j++) emit(me(1, 4, 0, 6'(j), 6'd56, 16 * j));    // 絵を置く (乱数の一部を0にして透明に)
    for (int j = 0; j < 16; j++) emit(ai(3'd2, 6'd62, 6'd62, 0));
    np -= 16;
    for (int j = 0; j < 16; j++) emit(me(0, 4, 0, 6'(j), 6'd56, 16 * j));
    for (int j = 0; j < 16; j++) emit(R(8'h12, 2'd0, 6'(32 + j), 6'(j), 6'd62));
    for (int j = 0; j < 16; j++) emit(ms(6'(j), 6'd57, 6'(32 + j), 8 * j));
    j0 = np;
    for (int j = 0; j < 8; j++) emit(me(0, 4, 0, 6'(j), 6'd57, 128 * j));    // 書けたか読み返す
    while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
    nld = 0;
    run(j0 + 8);
    $display("SPRITE 16x16: %0d cycles", stc - ldc[(64 / 64) * (3 + 32)] + 1);
    // 投げて隙間で働く: 32bitの割り算と、結果を使う足し算の間に、関係ない足し算を 0 / 30 個はさんでも、かかる時間は同じはず
    for (int e = 0; e < 2; e++) begin
      prologue();
      emit(ai(3'd2, 6'd33, 6'd33, 0));
      emit(ai(3'd0, 6'd33, 6'd33, 7));
      for (int j = 0; j < 8; j++) emit(ai(3'd2, 6'd0, 6'd0, 0));
      emit(R(8'h40, 2, 6'd50, 6'd56, 6'd33));
      for (int j = 0; j < 30 * e; j++) emit(ai(3'd0, 6'(j), 6'(j), 1));
      emit(ai(3'd0, 6'd51, 6'd50, 1));
      j0 = np;
      while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
      run(j0);
      dt[e] = dvc1 - dvc0;
    end
    $display("DIV32: use after %0d cycles, with 30 adds between %0d cycles", dt[0], dt[1]);
    if (dt[0] != 37 || dt[1] != 37) begin errors++; $display("ERROR: divide timing"); end
    // 割り算の端の値: 0, 1, -1, 最小の数, 7, -7 の全部の組を、全部の幅と種類で
    for (int e = 0; e < 4; e++) begin
      prologue();
      for (int j = 32; j < 38; j++) emit(ai(3'd2, 6'(j), 6'(j), 0));
      emit(ai(3'd0, 6'd33, 6'd33, 1));
      emit(ai(3'd0, 6'd34, 6'd34, -1));
      emit({4'd9, 2'd3, 6'd35, 6'd33, 2'd1, 6'd0, 6'((8 << e) - 1)});
      emit(ai(3'd0, 6'd36, 6'd36, 7));
      emit(ai(3'd0, 6'd37, 6'd37, -7));
      for (int f = 0; f < 4; f++) for (int j = 0; j < 36; j++)
        emit(R(8'h40 + 8'(f), 2'(e), 6'(j % 30), 6'(32 + j / 6), 6'(32 + j % 6)));
      j0 = np;
      while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
      run(j0);
    end
    // 小数を途切れなく流しながら、割り算 (整数、小数、平方根) を続けて投げる: 列の6番目が空くまで待つ場面と、待っている間の次の割り算
    for (int e = 0; e < 40; e++) begin
      prologue();
      for (int j = 33; j < 48; j++) emit(R(8'h01, 2, 6'(j), 6'd56, 6'(j - 33)));
      while (np < WORDS - 60) begin
        rd = 6'(33 + $urandom_range(6));
        case ($urandom_range(3))
          0: emit({4'd1, 2'd2, rd, 6'(40 + $urandom_range(7)), 6'(40 + $urandom_range(7)), 8'h40});
          1: emit({4'd1, 2'd2, rd, 6'(40 + $urandom_range(7)), 6'd0, 8'h41});
          default: emit(R(8'(8'h40 + $urandom_range(3)), 2'($urandom_range(e % 4)), rd, 6'(40 + $urandom_range(7)), 6'(40 + $urandom_range(7))));
        endcase
        for (int j = $urandom_range(55); j > 0; j--) emit({4'd1, 2'd2, 6'(j % 32), 6'(40 + $urandom_range(7)), 6'(40 + $urandom_range(7)), 8'($urandom_range(3, 1))});
      end
      j0 = np;
      while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
      run(j0);
    end
    // fence: I/O へのストアのすぐ後でも、読みは後に届く。fence がなければ追い越す (試験が効いていることの確認)
    for (int e = 0; e < 2; e++) begin
      prologue();
      for (int j = 0; j < 20; j++) emit(ai(3'd2, 6'd0, 6'd0, 0));
      emit(me(1, 3, 0, 6'd1, 6'd55, 0));
      if (e == 1) emit({4'd15, 2'd0, 6'd1, 20'd1});
      emit(me(0, 3, 0, 6'd2, 6'd55, 8));
      j0 = np;
      while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
      run(j0 + 1);
      if ((iowc < iorc) != (e == 1)) begin errors++; $display("ERROR: fence %0d: write %0d read %0d", e, iowc, iorc); end
    end
    // 自己書き換え: 1度走らせた命令を書き換え、書いてから16命令目で必ず新しいほうが走ること
    cold = 1;
    for (int e = 0; e < 40; e++) begin
      prologue();
      emit(ai(3'd2, 6'd33, 6'd33, 0)); emit(ai(3'd0, 6'd33, 6'd59, 1024));
      emit(ai(3'd2, 6'd35, 6'd35, 0));
      for (int j = 0; j < 12; j++) begin
        if (e % 4 == 3) begin                      // fence.i のすぐ次の命令を書き換える (もう取り出してある古いほうが走らないこと)
          pw[j] = ai(3'd0, 6'd34, 6'd34, $urandom_range(8191));
          emit(me(0, 2, 0, 6'd36, 6'd33, 4 * j));
          for (int k = 0; k < j % 5; k++) emit(ai(3'd0, 6'(k), 6'(k), 1));
          j0 = np + 2;
          emit(me(1, 2, 0, 6'd36, 6'd35, 4 * j0)); emit({4'd15, 2'd0, 6'd2, 20'd1}); emit(ai(3'd0, 6'd34, 6'd34, 1));
          continue;
        end
        j0 = np + ((e % 2 == 1) ? j % 3 + 7 : SMD + 4);                             // 書き換える命令の場所
        pw[j] = ai(3'd0, 6'd34, 6'd34, $urandom_range(8191));
        emit(me(0, 2, 0, 6'd36, 6'd33, 4 * j));
        emit(jc(1, 6'd62, j0 - np));               // 古いほうを1度呼ぶ
        emit(me(1, 2, 0, 6'd36, 6'd35, 4 * j0));                   // 書き換える
        if (e % 2 == 1) begin for (int k = 0; k < j % 3; k++) emit(ai(3'd0, 6'(k), 6'(k), 1)); emit({4'd15, 2'd0, 6'd2, 20'd1}); end
        else for (int k = 0; k < SMD - 2; k++) emit(ai(3'd0, 6'(k), 6'(k), 1));
        emit(jc(1, 6'd62, j0 - np));               // もう1度呼ぶ (呼ばれる命令 = 書いてから SMD 命令目)
        emit(jc(0, 0, 4));                     // 次の組へ
        while (np < j0) emit(ai(3'd2, 6'd0, 6'd0, 0));
        emit(ai(3'd0, 6'd34, 6'd34, 1));
        emit(jrr(0, 0, 6'd62, 0));
      end
      j0 = np;
      while (np < WORDS) emit(ai(3'd2, 6'd0, 6'd0, 0));
      run(j0 + 100);
    end
    irq_on = 1; lowlevel = 1;
    for (int g = 0; g < PROGS; g++) begin
      k = (g % 2 == 0) ? 6'h03 : 6'h1f;
      @(negedge clk) rst = 1; vr = (g % 5 < 2);
      prologue();
      while (np < WORDS) begin
        rd = 6'($urandom()) & k; rs = 6'($urandom()) & k;
        x = $urandom_range(40);
        emx = x;
        case ($urandom_range(3))
          0, 1: b = 6'd56;
          2: b = ($urandom_range(1) == 0) ? 6'd57 : 6'd55;
          default: b = 6'($urandom_range(61, 60));
        endcase
        if ($urandom_range(vr ? 2 : 5) == 0) b = 6'd58;            // 同じ行の、違う番地
        if ($urandom_range(15) == 0) b = 6'd55;           // I/O
        if ($urandom_range(15) == 0) b = 6'd63;
        sz = 3'($urandom_range(4));
        d = $urandom_range((g % 4 != 3) ? 31 : 255);
        if ($urandom_range(7) != 0) d = (d >> sz) << sz;  // ときどき、揃っていない番地
        if (x == 40) begin                                // cas。3回に2回は、先に読んだ値を期待して一致させる。前後に同じ所の読み書きを置くことも
          if (sz < 2) sz = 3'(2 + $urandom_range(1));
          sz = 3'(2 + (int'(sz) % 2));
          io = (b == 6'd55 || b == 6'd63);
          d = 4 * $urandom_range(7);                      // 行の中のいろいろな所。ときどき、揃っていない番地
          if ($urandom_range(5) == 0) d += $urandom_range(3);
          if (np < WORDS) emit(ai(3'd0, 6'd46, b, d));
          b = 6'd46;
          if (np < WORDS && $urandom_range(3) == 0) emit(me(1, sz, 0, 6'($urandom()) & k, b, 0));
          if (np < WORDS && $urandom_range(2) != 0) emit(io ? cs(sz[0], rs, rd, b) : me(0, sz, 0, rs, b, 0));    // I/O のふつうの読みは相手が違うので、cas で読む
          if (np < WORDS && sz[0] && $urandom_range(3) == 0) emit(R(8'h01, 3, rs, rs, 6'd55));     // 上の32bitだけ違う値を期待する
          if (np < WORDS) emit(cs(sz[0], rd, rs, b));
          if (np < WORDS && $urandom_range(1) == 0) emit(me(1'($urandom()), 3'($urandom_range(4)), 0, 6'($urandom()) & k, b, 8 * $urandom_range(3)));
        end
        else if (x < 3) begin
          d = (g % 3 == 0) ? $urandom_range(20, 1) : $urandom_range(40) - 15;
          if (d == 0) d = 1;
          // プロローグの中へは戻らない
          if (np + d < 122) d = 1;
          emit(bra(1'($urandom()), 2'($urandom()), rs, d));
        end
        else if (x < 7)  emit(me(0, sz, 1'($urandom()), rd, b, d));
        else if (x < 12) begin                            // 4回に1回は、すぐ同じ所を読む (転送)
          emit(me(1, sz, 1'($urandom()), rd, b, d));
          if (np < WORDS && $urandom_range(3) == 0) emit(me(0, sz, 1'($urandom()), rs, b, d));
        end
        else if (x < 13) emit(me(1, sz, 1'($urandom()), rd, 6'd58, d));
        else if (x < 14) emit(me(0, 3, 0, 6'($urandom_range(61, 60)), 6'd59, 8 * $urandom_range(127)));
        else if (x < 15) emit(ai(3'd2, rd, rs, $urandom_range(3)));
        else if (x < 18) begin
          w = {4'd9, 2'($urandom()), rd, rs, 2'($urandom_range(3, 1)), 6'd0, 6'($urandom())};
          if ($urandom_range(1) == 0) begin              // ext
            w[27:26] = 2'($urandom_range(3, 1)); w[13:0] = {8'd0, 1'($urandom()), 2'($urandom_range(int'(w[27:26]) - 1)), 3'd0};
          end
          emit(w);
        end
        else if (x < 21) emit(R(8'($urandom_range(8'h23, 8'h21)), 2'($urandom()), rd, rs, 6'($urandom()) & k));
        else if (x < 25) emit(R(8'($urandom_range(8'h32, 8'h30)), 2'($urandom_range(3, 1)), rd, rs, 6'($urandom()) & k));
        else if (x < 26 && np < WORDS - 1) begin          // 呼び出しと、その戻り番地を使ったジャンプ
          emit(jc(1, 6'd62, 1));
          emit(jrr(1'($urandom()), rd, 6'd62, 4 * $urandom_range(12, 1) + (($urandom_range(3) == 0) ? $urandom_range(3) : 0)));
        end
        else if (x < 29) begin                            // 小数。整数から作った値を種にすることも
          if (np < WORDS && $urandom_range(3) == 0) emit({4'd1, 1'b1, 1'($urandom()), rs, rs, 6'd0, 8'h20});
          if ($urandom_range(5) == 0) for (int j = 0; j < 3; j++) if (np < WORDS)       // 3種類の割り算を、間を空けずに続けて投げる
            emit(($urandom_range(3) == 0) ? R(8'($urandom_range(8'h43, 8'h40)), 2'($urandom()), 6'($urandom()) & k, rs, 6'($urandom()) & k)
                                          : {4'd1, 1'b1, 1'($urandom()), 6'($urandom()) & k, rs, 6'($urandom()) & k, 8'h40});
          if (np < WORDS) emit(flt(rd, rs, 6'($urandom()) & k));
          if (np < WORDS && $urandom_range(3) == 0) emit(flt(6'($urandom()) & k, rd, rs));
        end
        else if (x < 31) emit(bigi(rd, rs, 6'($urandom()) & k));
        else if (x < 32) emit(bigi(6'd32 | (rd & 6'h13), rs, 6'($urandom()) & k));
        else if (x < 34) emit(ms(rd, b, ($urandom_range(1) == 0) ? rs : 6'd32 | (rs & 6'h13), $urandom_range(3)));
        else if (x < 35) emit(R(8'($urandom_range(8'h43, 8'h40)), 2'($urandom()), rd, rs, 6'($urandom()) & k));
        else if (x < 36) emit(sy(1, 0, 0, $urandom_range(15)));
        else if (x < 37) case ($urandom_range(2))
          0: emit('0);
          1: emit('1);
          default: begin
            w = {4'd1, 28'($urandom())};
            for (int j = 0; j < 20; j++) if (legal(w) || j == 0) w = {4'($urandom_range(9)), 28'($urandom())};
            if (legal(w)) w = {4'd1, 28'($urandom())};
            emit(w);
          end
        endcase
        else if (x < 39 && $urandom_range(7) == 0) emit({4'd15, 2'd0, 6'($urandom_range(2, 1)), 20'd1});
        else if (x < 38) begin
          w = $urandom(); w[25:20] = rd;
          case ($urandom_range(4))
            0: w[31:28] = 4'd13;                         // li
            1: w[31:26] = {5'b11100, w[26]};             // lih, lipc
            default: begin w[31:28] = 4'($urandom_range(12, 9)); if (w[31:28] == 9) w[31:28] = 8; w[19:14] = rs; end
          endcase
          emit(w);
        end
        else begin
          w = R(8'($urandom_range(7, 1)), 2'($urandom()), rd, rs, 6'($urandom()) & k);
          if (w[7:0] == 3) w[7:0] = 1;
          if (w[7:0] > 3) w[27:26] = 0;
          emit(w);
        end
      end
      run(STEPS);
    end
    for (int j = 0; j < 272; j++)                        // 全部の命令が、少なくとも FP/5 回は走ったこと
      if (seen[j] < ((j >= 'h60 && j < 'h70) ? FP / 20 : FP / 5) && (j >= 256 ? !(j == 256) : legal({4'd0, 2'd0, 18'd0, 8'(j)}) || legal({4'd0, 2'd1, 18'd0, 8'(j)}))) begin
        errors++; $display("ERROR: op %h ran %0d times", j, seen[j]); end
    for (int j = 0; j < 512; j++) if (fseen[j] < FP / 5 && (legal({4'd1, 1'b1, 1'(j >> 8), 18'd0, 8'(j)}))) begin errors++; $display("ERROR: float op %h ran %0d times", j, fseen[j]); end
    if (mis < 5 * FP || exts < 5 * FP) begin errors++; $display("ERROR: misaligned %0d ext %0d", mis, exts); end
    if (casm < 2 * FP || casf < FP || casn < FP || xops < FP || casm - casn < FP / 4) begin errors++; $display("ERROR: cas %0d/%0d (%0d) shared %0d", casm, casf, casn, xops); end
    else $display("PASS cas: match %0d (memory %0d) differ %0d, i/o accesses %0d", casm, casn, casf, xops);
    // 本数に比例した下限: どの場面も十分に通ったこと
    if (errors == 0 && taken > 20 * FP && nott > 10 * FP && loads > 50 * FP && stores > 50 * FP && alias_st > 5 * FP
        && fwds > 3 * FP && missok > FP / 10 && bigs > 50 * FP && msts > 10 * FP && dirty > FP / 4
        && shs > 20 * FP && muls > 20 * FP && fills > 30 * FP && wbs > 40 * FP && vws > 5 * FP && vrs > 2 * FP && vqs > FP / 4 && ifills > 5 * FP && ndm > 30 * FP && iors > 5 * FP && iows > 5 * FP && irqs > 10 * FP && nests > FP / 4 && traps > 5 * FP && unds > 5 * FP && divs > 10 * FP && calls > 3 * FP && rets > 3 * FP)
      $display("PASS SREG=%0d seed %0d: %0d results, fill %0d (inst %0d) wb %0d dmiss %0d, vram w/fill/queued %0d/%0d/%0d, io r/w %0d/%0d, irq %0d (nested %0d), trap %0d, undef %0d, div %0d, shift %0d, mul %0d, call %0d, jr %0d, big %0d, mst %0d, dirty-zero %0d, taken %0d/%0d, load %0d, store %0d (miss %0d), forwards %0d, stalls %0d, imiss %0d",
               SREG, SEED, checked, fills, ifills, wbs, ndm, vws, vrs, vqs, iors, iows, irqs, nests, traps, unds, divs, shs, muls, calls, rets, bigs, msts, dirty, taken, nott, loads, stores, alias_st, fwds, dcyc, missok);
    else
      $display("FAIL SREG=%0d: errors=%0d checked=%0d taken=%0d/%0d load=%0d store=%0d/%0d fwd=%0d imiss=%0d shift=%0d mul=%0d call=%0d jr=%0d big=%0d mst=%0d dirty=%0d div=%0d irq=%0d/%0d trap=%0d und=%0d io=%0d/%0d fill=%0d/%0d wb=%0d dm=%0d vram=%0d/%0d/%0d",
               SREG, errors, checked, taken, nott, loads, stores, alias_st, fwds, missok, shs, muls, calls, rets, bigs, msts, dirty, divs, irqs, nests, traps, unds, iors, iows, fills, ifills, wbs, ndm, vws, vrs, vqs);
    $finish;
  end
endmodule
