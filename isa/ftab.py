# ftab.py -- frcpe / frsqe の表を作る (rtl/ftab_pkg.sv と emu/ftab.h)。仕様の一部なので、値を変えない
#   区間 128 個。値 = C0 - (C1 * l >> 10)、2^20 が 1.0。l は区間の中の位置 (10bit)
#   逆数: 区間 = 仮数の上 7bit / 逆平方根: 区間 = {指数が奇数か, 仮数の上 6bit}
import os
from math import sqrt
def seg(s, a, w):                            # 両端とまん中の誤差がつりあう直線
    f = (lambda x: 1 / sqrt(x)) if s else (lambda x: 1 / x)
    m = (f(a + w) - f(a)) / w
    t = (-2 * m) ** (-2 / 3) if s else sqrt(-1 / m)
    e = (f(a) + m * (t - a) - f(t)) / 2
    return round((f(a) - e) * 2**20), round(-m * w * 2**20)
T = [[seg(0, 1 + i / 128, 1 / 128) for i in range(128)],
     [seg(1, 1 + i / 64, 1 / 64) if i < 64 else seg(1, 2 + (i - 64) / 32, 1 / 32) for i in range(128)]]
assert all(c0 < 2**20 and c1 < 2**14 for t in T for c0, c1 in t)
D = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
def put(p, t):
    p = os.path.join(D, p)
    if not os.path.exists(p) or open(p).read() != t: open(p, 'w').write(t)
o = ['// 自動生成 (python3 isa/ftab.py)。{C0 20bit, C1 14bit}。引数は {逆平方根か, 区間}', 'package ftab_pkg;', '  function automatic logic [33:0] f_tab(logic [7:0] i);', '    unique case (i)']
o += [f"      8'd{128*s+i}: f_tab = {{20'd{c0}, 14'd{c1}}};" for s in (0, 1) for i, (c0, c1) in enumerate(T[s])]
put('rtl/ftab_pkg.sv', '\n'.join(o + ['    endcase', '  endfunction', 'endpackage']) + '\n')
put('emu/ftab.h', '// 自動生成 (python3 isa/ftab.py)\nstatic const int ftab[2][128][2] = {\n' + ',\n'.join('{' + ', '.join(f'{{{a},{b}}}' for a, b in t) + '}' for t in T) + '};\n')
