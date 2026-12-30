// tb_smp.sv -- NC 個の Pisces と共有 RAM。cas の錠と、cas だけの足し算 (sim/smp.py)
`timescale 1ns/1ps
module tb_smp;
  parameter int NC = 2, CNT = 2000, NOLOCK = 0, SEED = 1;
  parameter string PROG = "smp.mem";
  logic clk = 0, rst = 1; always #2 clk = ~clk;
  logic [31:0] prog [0:8191];
  logic fi_we = 0, fd_we = 0; logic [39:0] f_addr = 0; logic [127:0] f_data = 0;
  logic [NC-1:0] req, we, lock, ack, own1; logic [39:0] addr [0:NC-1]; logic [15:0] be [0:NC-1]; logic [127:0] wd [0:NC-1]; logic [127:0] rd;
  logic own_v; logic [7:0] own;
  logic [NC-1:0] p_we, p_re; logic [39:0] p_wa [0:NC-1], p_ra [0:NC-1]; logic [15:0] p_be [0:NC-1]; logic [127:0] p_wd [0:NC-1]; logic [63:0] p_rd [0:NC-1];
  logic [NC-1:0] crst = '1, done = '0, bad = '0;
  int errors = 0, takes = 0, dbl = 0, switches = 0, prev = -1, acc = 0, casd = 0, cyc = 0;
  bit held = 0;
  logic [NC-1:0] late = '0;                                    // 揺らさないと CPU どうしの歩調が揃って、間に入る場面が出ない
  always @(posedge clk) for (int i = 0; i < NC; i++) late[i] <= ($urandom_range(3) != 0);
  shared_ram #(.N(NC), .NOLOCK(NOLOCK)) u_ram (.clk, .rst, .req, .we, .lock, .late, .addr, .be, .wdata(wd), .p_we, .p_re, .p_wa, .p_ra, .p_be, .p_wd, .p_rd, .ack, .rdata(rd), .own_v, .own);
  for (genvar i = 0; i < NC; i++) begin : c
    logic io_we, io_re; logic [39:0] io_addr, io_raddr; logic [127:0] io_data; logic [63:0] io_rdata, idr; logic mv, rsel; logic [15:0] io_be;
    assign p_we[i] = io_we & io_addr[37]; assign p_re[i] = io_re & io_raddr[37]; assign p_wa[i] = io_addr; assign p_ra[i] = io_raddr; assign p_be[i] = io_be; assign p_wd[i] = io_data;   // [37] = 1 が共有 RAM (決めているのはこの配線)
    assign io_rdata = rsel ? p_rd[i] : idr;
    logic [7:1] irq = '0; logic irqa; logic [2:0] irqn;
    int_core u (.clk, .rst(crst[i]), .i_irq(7'd0), .o_irq_ack(irqa), .o_irq_n(irqn), .fi_we, .fd_we, .f_addr, .f_data, .o_valid(), .o_imiss(), .o_dmiss(), .o_rd(), .o_data(),
      .io_we, .io_addr, .io_be, .io_data, .io_re, .io_raddr, .io_rdata,
      .m_valid(mv), .m_ready(1'b0), .m_we(), .m_addr(), .m_wdata(), .m_rvalid(1'b0), .m_rdata(128'd0), .m_rpop(),
      .x_req(req[i]), .x_we(we[i]), .x_lock(lock[i]), .x_addr(addr[i]), .x_be(be[i]), .x_wdata(wd[i]), .x_ack(ack[i]), .x_rdata(rd));
    always @(posedge clk) begin
      rsel <= io_raddr[37];
      idr <= io_raddr[5] ? 64'($urandom()) : 64'(i);
      if (!crst[i] && io_we && ~io_addr[37] && io_addr[4]) begin done[i] <= 1; bad[i] <= (io_data[63:0] != 0); end
    end
  end
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    for (int i = 0; i < NC; i++) if (ack[i]) begin
      acc <= acc + 1;
      if (NOLOCK == 0 && own_v && own != 8'(i)) begin errors++; $display("ERROR cpu %0d entered while %0d holds the lock", i, own); end
      if (we[i] && addr[i][11:0] == 0) begin                   // 錠の番地
        if (wd[i][31:0] != 0) begin
          takes <= takes + 1; if (held) dbl <= dbl + 1; held <= 1;
          if (prev != i) switches <= switches + 1;
          prev <= i;
        end else held <= 0;
      end
      if (lock[i] & ~we[i]) casd <= casd + 1;
    end
  end
  initial begin
    logic [63:0] a, b; logic [31:0] w;
    void'($urandom(SEED));
    $readmemh(PROG, prog);
    for (int k = 0; k < 8192; k++) begin @(negedge clk); fi_we = 1; f_addr = 40'(4 * k); f_data = 128'(prog[k]); end
    @(negedge clk) fi_we = 0;
    for (int k = 0; k < 32768; k += 16) begin @(negedge clk); fd_we = 1; f_addr = 40'(k); f_data = '0; end
    @(negedge clk) fd_we = 0;
    repeat (4) @(negedge clk);
    rst = 0;
    for (int i = 0; i < NC; i++) begin repeat ($urandom_range(40)) @(negedge clk); crst[i] = 0; end      // 走り出しをずらす
    for (int k = 0; k < CNT * NC * 2000 && done != '1; k++) @(negedge clk);
    a = u_ram.mem[1][63:0]; b = u_ram.mem[3][63:0]; w = u_ram.mem[4][31:0];
    if (done != '1) begin errors++; $display("ERROR: stopped, done %b", done); end
    if (bad != 0) begin errors++; $display("ERROR: another cpu was inside the lock (%b)", bad); end
    if (dbl != 0) begin errors++; $display("ERROR: %0d double acquires", dbl); end
    if (a != 64'(NC * CNT) || b != 64'(NC * CNT) || w != 32'(NC * CNT)) begin errors++; $display("ERROR: counters %0d %0d %0d, want %0d", a, b, w, NC * CNT); end
    if (switches < CNT / 20) begin errors++; $display("ERROR: only %0d hand-overs", switches); end
    $display("%s smp cpus %0d nolock %0d seed %0d: counters %0d %0d %0d, takes %0d (hand-overs %0d, double %0d), cas %0d, accesses %0d, cycles %0d",
             errors == 0 ? "PASS" : "FAIL", NC, NOLOCK, SEED, a, b, w, takes, switches, dbl, casd, acc, cyc);
    $finish;
  end
endmodule
