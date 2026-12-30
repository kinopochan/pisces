// shared_ram.sv -- 全部の CPU が共有する RAM と調停役 (シミュレーション用。実機は CPU が1つなので置いていない)。
//   決まり: 前に受けた CPU の次から順に見る (番号の小さい方をいつも勝たせると、固まりうる)。
//   cas だけがここを通る。ふつうの読み書き (p_*) は待たせない別の口から入り、LOCK も見ない
//   返事をしたサイクルに LOCK が立っていれば、その CPU が持ち主になり、LOCK が下りるまで、ほかには返事をしない。
//   NOLOCK = 1 は LOCK を見ない (試験が効いていることの確認)。NOLOCK = 2 は 64 回に1回だけ見落とす
`default_nettype none
module shared_ram #(parameter int N = 2, AW = 8, NOLOCK = 0) (
  input  wire logic         clk, rst,
  input  wire logic [N-1:0] req, we, lock,
  input  wire logic [N-1:0] late,                   // この CPU の要求は、まだ見えていないことにする (届く時刻を揺らす)
  input  wire logic [39:0]  addr  [0:N-1],
  input  wire logic [15:0]  be    [0:N-1],
  input  wire logic [127:0] wdata [0:N-1],
  input  wire logic [N-1:0] p_we, p_re,
  input  wire logic [39:0]  p_wa  [0:N-1], p_ra [0:N-1],
  input  wire logic [15:0]  p_be  [0:N-1],
  input  wire logic [127:0] p_wd  [0:N-1],
  output logic [63:0]       p_rd  [0:N-1],          // p_re の次のサイクル
  output logic [N-1:0]      ack,                    // 受けた要求を、次のサイクルに済ませて返事をする
  output logic [127:0]      rdata,
  output logic              own_v,
  output logic [7:0]        own
);
  logic [127:0] mem [0:(1 << AW)-1];
  logic [7:0]   g, last;
  logic         gv;
  int           locks;
  wire logic    skip = (NOLOCK == 1) | ((NOLOCK == 2) & (locks % 64 == 63));
  always_comb begin
    gv = 1'b0; g = '0;
    for (int i = 1; i <= N; i++) begin
      automatic int c = (int'(last) + i) % N;
      if (!gv && req[c] && !late[c] && !ack[c] && (!own_v || own == 8'(c))) begin gv = 1'b1; g = 8'(c); end
    end
  end
  always_ff @(posedge clk) begin
    ack <= '0;
    for (int i = 0; i < N; i++) begin
      if (p_re[i]) p_rd[i] <= 64'(mem[p_ra[i][4 +: AW]] >> (8 * p_ra[i][3:0]));
      if (p_we[i]) for (int b = 0; b < 16; b++) if (p_be[i][b]) mem[p_wa[i][4 +: AW]][8*b +: 8] <= p_wd[i][8*b +: 8];
    end
    if (rst) begin own_v <= 1'b0; own <= '0; last <= '0; locks <= 0; end
    else begin
      if (own_v & ~lock[own]) own_v <= 1'b0;
      if (gv) begin
        ack[g] <= 1'b1; last <= g; rdata <= mem[addr[g][4 +: AW]];
        if (we[g]) for (int b = 0; b < 16; b++) if (be[g][b]) mem[addr[g][4 +: AW]][8*b +: 8] <= wdata[g][8*b +: 8];
        if (lock[g] & ~we[g]) begin locks <= locks + 1; if (~skip) begin own_v <= 1'b1; own <= g; end end
      end
    end
  end
  initial for (int i = 0; i < (1 << AW); i++) mem[i] = '0;
endmodule
`default_nettype wire
