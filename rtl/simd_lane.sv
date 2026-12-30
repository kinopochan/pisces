// simd_lane.sv -- 64bit 分の足し算、引き算、論理。結果のレジスタと、直前の結果の転送まで
`default_nettype none

package alu_pkg;
  typedef enum logic [2:0] {
    OP_ADD = 3'd0, OP_SUB = 3'd1, OP_AND = 3'd2, OP_OR = 3'd3,
    OP_XOR = 3'd4, OP_LONG = 3'd5   // LONG: ロード/FP等の結果を書き込む予約スロット
  } op_t;
endpackage

// 64bitレーン。各バイトの下に制御ビットを1つ挟んだ72bitの桁上げチェーン1本で
// 8/16/32/64bit要素の加減算を行う。
//   要素の境界: 制御ビット = sub + sub (下からの桁上げを止め、sub を注入)
//   それ以外  : 制御ビット = 1 + 0     (下からの桁上げを通す)
module simd_lane (
  input  wire logic        clk,
  input  wire logic [63:0] a_q, b_q,        // RRで読んだオペランド
  input  wire logic        fwd_a, fwd_b,    // 直前の結果を使う
  input  wire logic        sub,
  input  wire logic [7:0]  brk,             // バイトgが要素の先頭なら1
  input  wire logic [1:0]  lsel,            // 0:AND 1:OR 2:XOR 3:LONG
  input  wire logic        use_sum,
  input  wire logic [63:0] long_q,
  output logic      [63:0] res_q
);
  logic [63:0] a, b, bx, sum, alt;
  logic [71:0] ca, cb, cs;

  assign a  = fwd_a ? res_q : a_q;
  assign b  = fwd_b ? res_q : b_q;
  assign bx = b ^ {64{sub}};

  always_comb begin
    for (int g = 0; g < 8; g++) begin
      ca[9*g]        = brk[g] ? sub : 1'b1;
      cb[9*g]        = brk[g] & sub;
      ca[9*g+1 +: 8] = a [8*g +: 8];
      cb[9*g+1 +: 8] = bx[8*g +: 8];
    end
  end

  assign cs = ca + cb;

  always_comb begin
    for (int g = 0; g < 8; g++) sum[8*g +: 8] = cs[9*g+1 +: 8];
    unique case (lsel)
      2'd0:    alt = a & bx;
      2'd1:    alt = a | bx;
      2'd2:    alt = a ^ bx;
      default: alt = long_q;
    endcase
  end

  always_ff @(posedge clk) res_q <= use_sum ? sum : alt;
endmodule
`default_nettype wire
