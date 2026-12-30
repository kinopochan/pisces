# isa.py -- 命令の表 (ただ1つの元)。python3 isa/isa.py で、重なりを調べ、docs/isa.md の表を書き直す
#   形: 32文字の並び。上の桁から。0/1 = 固定、w = 幅、d/a/b = rd/ra/rb、i = 即値、n = 小さな数、s = 符号、z = 元の幅、- = 使わない (0 を書く)
import re, sys, os
def R(major, func, rb='bbbbbb'): return f'{major:04b}' + 'ww' + 'dddddd' + 'aaaaaa' + rb + f'{func:08b}'
def I(major): return f'{major:04b}' + 'ww' + 'dddddd' + 'aaaaaa' + 'i' * 14
W4, W3 = 'bhwd', 'hwd'          # 使える幅
# (組, 名前, 書き方, 形, 幅, はたらき, 状態)   状態 (作ったときの記録。表には出さない): ○ = はじめの試作にあった、＋ = 第1版で足した
T = [
 ('計算', 'add',    'add.w rd, ra, rb',    R(0,0x01), W4, 'rd = ra + rb', '○'),
 ('計算', 'sub',    'sub.w rd, ra, rb',    R(0,0x02), W4, 'rd = ra - rb', '○'),
 ('計算', 'and',    'and rd, ra, rb',      R(0,0x04).replace('ww','00'), '', 'rd = ra & rb', '○'),
 ('計算', 'or',     'or rd, ra, rb',       R(0,0x05).replace('ww','00'), '', 'rd = ra \\| rb', '○'),
 ('計算', 'xor',    'xor rd, ra, rb',      R(0,0x06).replace('ww','00'), '', 'rd = ra ^ rb', '○'),
 ('計算', 'andn',   'andn rd, ra, rb',     R(0,0x07).replace('ww','00'), '', 'rd = ra & ~rb', '＋'),
 ('計算', 'addi',   'addi.w rd, ra, imm',  I(8),  W4, 'rd = ra + imm14', '○'),
 ('計算', 'andi',   'andi.w rd, ra, imm',  I(10), W4, 'rd = ra & imm14', '○'),
 ('計算', 'ori',    'ori.w rd, ra, imm',   I(11), W4, 'rd = ra \\| imm14', '○'),
 ('計算', 'xori',   'xori.w rd, ra, imm',  I(12), W4, 'rd = ra ^ imm14。-1 で反転', '○'),
 ('定数', 'li',     'li.w rd, imm',        '1101' + 'ww' + 'dddddd' + 'i'*20, W4, 'rd = imm20 (全要素に同じ値)', '＋'),
 ('定数', 'lih',    'lih rd, imm',         '1110' + '00' + 'dddddd' + 'i'*20, '', 'rd = imm20 << 12 (64bit に符号を広げ、上下の 64bit に同じ値)。addi や ld と2つで、32bit の定数や番地になる', '＋'),
 ('定数', 'lipc',   'lipc rd, 行き先',     '1110' + '01' + 'dddddd' + 'i'*20, '', 'rd = この命令の番地 + imm20 * 4。上の 64bit は 0', '＋'),
 ('桁ずらし', 'shl',  'shl.w rd, ra, rb',  R(0,0x21), W4, 'ra を左へ rb だけずらす (量は全要素で同じ)', '○'),
 ('桁ずらし', 'shr',  'shr.w rd, ra, rb',  R(0,0x22), W4, '右へ。上から 0', '○'),
 ('桁ずらし', 'sar',  'sar.w rd, ra, rb',  R(0,0x23), W4, '右へ。上から符号', '○'),
 ('桁ずらし', 'shli', 'shli.w rd, ra, n',  '1001wwddddddaaaaaa01------nnnnnn'.replace('------','000000'), W4, '左へ n', '○'),
 ('桁ずらし', 'shri', 'shri.w rd, ra, n',  '1001wwddddddaaaaaa10000000nnnnnn', W4, '右へ n。上から 0', '○'),
 ('桁ずらし', 'sari', 'sari.w rd, ra, n',  '1001wwddddddaaaaaa11000000nnnnnn', W4, '右へ n。上から符号', '○'),
 ('桁ずらし', 'ext',  'sext.d.w rd, ra',   '1001wwddddddaaaaaa00000000szz000', W3, '各要素の下の部分 (b/h/w) を、要素いっぱいに広げる。s=1 符号 (sext) / s=0 ゼロ (zext)', '＋'),
 ('掛け算', 'mul',   'mul.w rd, ra, rb',   R(0,0x30), W3, '積の下半分', '○'),
 ('掛け算', 'mulhu', 'mulhu.w rd, ra, rb', R(0,0x31), W3, '積の上半分 (符号なし)', '○'),
 ('掛け算', 'mulhs', 'mulhs.w rd, ra, rb', R(0,0x32), W3, '積の上半分 (符号つき)', '○'),
 ('割り算', 'divu',  'divu.w rd, ra, rb',  R(0,0x40), W4, '商 (符号なし)。一番下の要素だけ', '○'),
 ('割り算', 'divs',  'divs.w rd, ra, rb',  R(0,0x41), W4, '商 (符号つき、0 の方へ切り捨て)', '○'),
 ('割り算', 'remu',  'remu.w rd, ra, rb',  R(0,0x42), W4, '余り (符号なし)', '○'),
 ('割り算', 'rems',  'rems.w rd, ra, rb',  R(0,0x43), W4, '余り (符号は割られる数と同じ)', '○'),
 ('一口', 'cmpeq',  'cmpeq.b rd, ra, rb',  R(0,0x10), W4, '等しい要素は全部 1 (-1)、違えば 0', '○'),
 ('一口', 'cmpgt',  'cmpgt.w rd, ra, rb',  R(0,0x11), W4, 'ra > rb なら -1 (符号つき)', '○'),
 ('一口', 'cmpgtu', 'cmpgtu.w rd, ra, rb', R(0,0x12), W4, 'ra > rb なら -1 (符号なし)', '○'),
 ('一口', 'mins',   'mins.w rd, ra, rb',   R(0,0x13), W4, '小さい方 (符号つき)', '＋'),
 ('一口', 'maxs',   'maxs.w rd, ra, rb',   R(0,0x14), W4, '大きい方 (符号つき)', '＋'),
 ('一口', 'minu',   'minu.b rd, ra, rb',   R(0,0x15), W4, '小さい方 (符号なし)', '＋'),
 ('一口', 'maxu',   'maxu.b rd, ra, rb',   R(0,0x16), W4, '大きい方 (符号なし)', '＋'),
 ('一口', 'sel',    'sel rd, ra, rb',      R(0,0x17).replace('ww','00'), '', 'rd のビットが 1 の所は ra、0 の所は rb', '○'),
 ('一口', 'shuf',   'shuf rd, ra, rb',     R(0,0x18).replace('ww','00'), '', 'rb の各バイトを番号にして、ra の16バイトから拾う。番号は下の 4bit だけ見る。最上位が 1 なら 0', '○'),
 ('一口', 'shuf2',  'shuf2 rd, ra, rb',    R(0,0x19).replace('ww','00'), '', 'rb の各バイトを番号にして、前の rd (0..15) と ra (16..31) の32バイトから拾う。番号は下の 5bit だけ見る。最上位が 1 なら 0', '＋'),
 ('一口', 'splat',  'splat.w rd, ra',      R(0,0x1a,'000000'), W4, '一番下の要素を、全要素に配る', '＋'),
 ('一口', 'msk',    'msk.b rd, ra',        R(0,0x1b,'000000'), W4, '各要素の最上位ビットを、下から順に集めて1つの数にする', '＋'),
 ('一口', 'clz',    'clz.w rd, ra',        R(0,0x1c,'000000'), W4, '上から続く 0 の数 (全部 0 なら幅)', '＋'),
 ('一口', 'ctz',    'ctz.w rd, ra',        R(0,0x1d,'000000'), W4, '下から続く 0 の数 (全部 0 なら幅)', '＋'),
 ('一口', 'algn',   'algn rd, ra, rb, n',  '000000ddddddaaaaaabbbbbb0110nnnn', '', 'ra の上に rb をつないだ32バイトの、n バイト目から16バイト', '＋'),
 ('端で止まる', 'addss', 'addss.h rd, ra, rb', R(0,0x50), 'bh', '符号つきの足し算。あふれたら一番大きい (小さい) 値で止まる', '＋'),
 ('端で止まる', 'addus', 'addus.b rd, ra, rb', R(0,0x51), 'bh', '符号なしの足し算。あふれたら全部 1 で止まる', '＋'),
 ('端で止まる', 'subss', 'subss.h rd, ra, rb', R(0,0x52), 'bh', '符号つきの引き算。端で止まる', '＋'),
 ('端で止まる', 'subus', 'subus.b rd, ra, rb', R(0,0x53), 'bh', '符号なしの引き算。0 で止まる', '＋'),
 ('端で止まる', 'avgu',  'avgu.b rd, ra, rb',  R(0,0x54), 'bh', '(ra + rb + 1) / 2。途中であふれない。半透明に使う', '＋'),
 ('メモリ', 'ld',   'ld.w rd, imm(ra)',    '0100wwddddddaaaaaa00' + 'i'*12, W4, '1要素を読む。上は全部 0', '○'),
 ('メモリ', 'lds',  'lds.w rd, imm(ra)',   '0100wwddddddaaaaaa01' + 'i'*12, 'bhw', '1要素を読み、64bit まで符号を広げる', '○'),
 ('メモリ', 'ld.q', 'ld.q rd, imm(ra)',    '010000ddddddaaaaaa10' + 'i'*12, '', '16バイト読む', '○'),
 ('メモリ', 'st',   'st.w rd, imm(ra)',    '0101wwddddddaaaaaa00' + 'i'*12, W4, 'rd の一番下の要素を書く', '○'),
 ('メモリ', 'st.q', 'st.q rd, imm(ra)',    '010100ddddddaaaaaa10' + 'i'*12, '', '16バイト書く', '○'),
 ('メモリ', 'stm',  'stm rd, imm(ra), rb', '001100ddddddaaaaaabbbbbb' + 'i'*8, '', '透過ストア。rb の各バイトの最上位が 1 の所だけ、rd を書く。番地 = ra + imm8 * 16', '○'),
 ('メモリ', 'cas',  'cas.w rd, rb, (ra)',  '0011wwddddddaaaaaabbbbbb00000000', 'wd', '(ra) が rb と同じなら rd を書く。どちらでも rd = 前の値 (ld と同じ形)。間に割り込みは入らない。前後のメモリ操作とは順番どおり', '○'),
 ('曲がる', 'bz',   'bz.w ra, 行き先',     '0110wwiiiiiiaaaaaa' + 'i'*14, W4, '一番下の要素が 0 なら、この命令 + imm20 * 4 へ', '○'),
 ('曲がる', 'bnz',  'bnz.w ra, 行き先',    '0111wwiiiiiiaaaaaa' + 'i'*14, W4, '0 でなければ', '○'),
 ('曲がる', 'j',    'j 行き先',            '1111' + '00' + '000000' + 'i'*20, '', 'この命令 + imm20 * 4 へ', '○'),
 ('曲がる', 'call', 'call rd, 行き先',     '1111' + '01' + 'dddddd' + 'i'*20, '', 'rd = 次の命令の番地、そして跳ぶ', '○'),
 ('曲がる', 'jr',   'jr imm(ra)',          '1111' + '10' + '000000' + 'aaaaaa' + '00' + 'i'*12, '', 'ra + imm12 (バイト) へ', '○'),
 ('曲がる', 'callr','callr rd, imm(ra)',   '1111' + '11' + 'dddddd' + 'aaaaaa' + '00' + 'i'*12, '', 'rd = 次の命令の番地、そして ra + imm12 へ', '○'),
 ('曲がる', 'fence',  'fence',             '1111' + '00' + '000001' + '0'*19 + '1', '', '前のストアが I/O に届いてから、次へ進む', '＋'),
 ('曲がる', 'fence.i','fence.i',           '1111' + '00' + '000010' + '0'*19 + '1', '', '前のストアで書き換えた命令が、次の命令から必ず新しく見える', '＋'),
 ('仕組み', 'trap', 'trap n',              '0010' + '00' + '0'*12 + '00nnnn' + '00000001', '', 'n = 0..15。ハンドラへ', '○'),
 ('仕組み', 'rte',  'rte',                 '0010' + '00' + '0'*12 + '000000' + '00000010', '', 'ハンドラから戻る', '○'),
 ('仕組み', 'mfs',  'mfs rd, 特殊',        '0010' + '00' + 'dddddd' + '000000' + '000nnn' + '00000011', '', '特殊レジスタを読む', '○'),
 ('仕組み', 'mts',  'mts 特殊, ra',        '0010' + '00' + '000000' + 'aaaaaa' + '000nnn' + '00000100', '', '特殊レジスタに書く', '○'),
 ('小数の計算', 'fadd', 'fadd.w rd, ra, rb', R(1,0x01), 'wd', 'ra + rb', '○'),
 ('小数の計算', 'fsub', 'fsub.w rd, ra, rb', R(1,0x02), 'wd', 'ra - rb', '○'),
 ('小数の計算', 'fmul', 'fmul.w rd, ra, rb', R(1,0x03), 'wd', 'ra * rb', '○'),
 ('小数の計算', 'fma', 'fma.w rd, ra, rb', R(1,0x04), 'wd', 'rd = rd + ra * rb (丸めは最後に1回だけ)', '○'),
 ('小数の計算', 'fnma', 'fnma.w rd, ra, rb', R(1,0x05), 'wd', 'rd = rd - ra * rb (同上)', '○'),
 ('小数の計算', 'fms', 'fms.w rd, ra, rb', R(1,0x06), 'wd', 'rd = ra * rb - rd (同上)', '○'),
 ('小数の計算', 'fneg', 'fneg.w rd, ra', R(1,0x08,'000000'), 'wd', '符号を反転', '○'),
 ('小数の計算', 'fabs', 'fabs.w rd, ra', R(1,0x09,'000000'), 'wd', '絶対値', '○'),
 ('小数を比べる', 'fcmpeq', 'fcmpeq.w rd, ra, rb', R(1,0x10), 'wd', '等しければ -1、違えば 0。NaN が混ざれば、比較はどれも 0', '○'),
 ('小数を比べる', 'fcmpgt', 'fcmpgt.w rd, ra, rb', R(1,0x11), 'wd', 'ra > rb なら -1', '○'),
 ('小数を比べる', 'fcmpge', 'fcmpge.w rd, ra, rb', R(1,0x12), 'wd', 'ra >= rb なら -1', '○'),
 ('小数を比べる', 'fmin', 'fmin.w rd, ra, rb', R(1,0x13), 'wd', '小さい方。等しければ ra。片方が NaN なら、もう片方', '○'),
 ('小数を比べる', 'fmax', 'fmax.w rd, ra, rb', R(1,0x14), 'wd', '大きい方。等しければ ra。片方が NaN なら、もう片方', '○'),
 ('小数を変える', 'itof', 'itof.w rd, ra', R(1,0x20,'000000'), 'wd', '同じ幅の符号つき整数から', '○'),
 ('小数を変える', 'utof', 'utof.w rd, ra', R(1,0x21,'000000'), 'wd', '同じ幅の符号なし整数から', '○'),
 ('小数を変える', 'ftoi', 'ftoi.w rd, ra', R(1,0x22,'000000'), 'wd', '同じ幅の符号つき整数へ。0 の方へ切り捨て、入らなければ端で止まる。NaN は 0', '○'),
 ('小数を変える', 'ftou', 'ftou.w rd, ra', R(1,0x23,'000000'), 'wd', '符号なし整数へ。負の数は 0', '○'),
 ('小数を変える', 'fwiden', 'fwiden.d rd, ra', R(1,0x24,'000000'), 'd', '下の `f32` 2つを `f64` 2つに', '○'),
 ('小数を変える', 'fnarrow', 'fnarrow.w rd, ra', R(1,0x25,'000000'), 'w', '`f64` 2つを、下の `f32` 2つに (丸める)。上は 0', '○'),
 ('小数を変える', 'frndn', 'frndn.w rd, ra', R(1,0x28,'000000'), 'wd', '小数のまま、近い方の整数へ (まん中なら偶数)', '○'),
 ('小数を変える', 'frndz', 'frndz.w rd, ra', R(1,0x29,'000000'), 'wd', '0 の方の整数へ', '○'),
 ('小数を変える', 'ffloor', 'ffloor.w rd, ra', R(1,0x2a,'000000'), 'wd', '下の整数へ', '○'),
 ('小数を変える', 'fceil', 'fceil.w rd, ra', R(1,0x2b,'000000'), 'wd', '上の整数へ', '○'),
 ('小数を割る、開く', 'frcpe', 'frcpe.w rd, ra', R(1,0x30,'000000'), 'w', 'おおよその 1 / ra (誤差 2^-15.9)', '○'),
 ('小数を割る、開く', 'frsqe', 'frsqe.w rd, ra', R(1,0x31,'000000'), 'w', 'おおよその 1 / √ra (誤差 2^-15.6)', '○'),
 ('小数を割る、開く', 'fdiv', 'fdiv.w rd, ra, rb', R(1,0x40), 'wd', 'ra / rb。正しく丸める。一番下の要素だけで、上は 0', '○'),
 ('小数を割る、開く', 'fsqrt', 'fsqrt.w rd, ra', R(1,0x41,'000000'), 'wd', '√ra。同上', '○'),
]
# 取っておく場所 (今は未実装命令)
RES = [
 ('0001' + '0' + '-'*27, '小数のほかの幅'),
 ('0010' + '-'*20 + '1111' + '-'*4, '**永久に未実装**と約束する範囲。OS の呼び出しや、ソフトでの命令の代行に自由に使ってよい'),
]
WC = dict(b=0, h=1, w=2, d=3)
def variants():                  # 幅を展開した (名前, 固定ビットのマスク, 値)
    for g, name, syn, f, ws, *_ in T:
        assert len(f) == 32, (name, len(f), f)
        for w in (ws or ' '):
            p = f.replace('ww', f'{WC[w]:02b}', 1) if w != ' ' else f
            assert 'w' not in p, name
            if name == 'ext':    # 元の幅は、先の幅より狭いものだけ
                for z in range(WC[w]): yield f'ext.{w}.{"bhw"[z]}', *mv(p.replace('zz', f'{z:02b}'))
            else: yield name + (f'.{w}' if w != ' ' else ''), *mv(p)
def mv(p): return sum(1 << (31 - i) for i, c in enumerate(p) if c in '01'), sum(1 << (31 - i) for i, c in enumerate(p) if c == '1')
def decode(x): return [n for n, m, v in V if x & m == v]
V = list(variants())
def check():
    for i, (n, m, v) in enumerate(V):
        for n2, m2, v2 in V[i+1:]: assert (v ^ v2) & m & m2, f'重なり: {n} と {n2}'
    for x in (0, 0xffffffff): assert not decode(x), (hex(x), decode(x))
    for p, why in RES:
        m, v = mv(p)
        for n, m2, v2 in V: assert (v ^ v2) & m & m2, f'取っておく場所と重なり: {n} {why}'
    import random; random.seed(1)
    N = 200000; hit = sum(bool(decode(random.getrandbits(32))) for _ in range(N))
    return hit / N
# コアの分類 (命令キャッシュの余りの4ビットに入れる)。0 = 未実装
CLS = 'UND ONE X SH Y MUL DIV LD ST FS FP BR JMP CALL SYS MFS'.split()
KIND = {'桁ずらし': 'SH', '掛け算': 'MUL', '割り算': 'DIV', '端で止まる': 'Y', '計算': 'ONE', '定数': 'ONE', '一口': 'Y', '小数の計算': 'FP', '小数を比べる': 'FS', '小数を変える': 'FP', '小数を割る、開く': 'FP'}
NAME = dict(cmpeq='X', cmpgt='X', cmpgtu='X', sel='X', shuf='X', ld='LD', lds='LD', cas='LD', st='ST', stm='ST', fneg='FS', fabs='FS', fdiv='DIV', fsqrt='DIV', bz='BR', bnz='BR', j='JMP', jr='JMP',
            call='CALL', callr='CALL', trap='SYS', rte='SYS', mts='SYS', mfs='MFS')
NAME['ld.q'] = 'LD'; NAME['st.q'] = 'ST'; NAME['fence'] = NAME['fence.i'] = 'JMP'
def sv():
    o = ['// 自動生成 (python3 isa/isa.py)。手で直さない。命令の表から作った分類。0 = 未実装命令', 'package dec_pkg;',
         '  typedef enum logic [3:0] { ' + ', '.join(f'C_{c}' for c in CLS) + ' } cls_t;',
         '  function automatic logic [3:0] f_pre(logic [31:0] i);', '    casez (i)']
    group = {t[1]: t[0] for t in T}
    for n, m, v in V:
        b = n.split('.')[0] if n not in ('ld.q', 'st.q', 'fence.i') else n
        pat = ''.join('?' if not m >> k & 1 else str(v >> k & 1) for k in range(31, -1, -1))
        o.append(f"      32'b{pat}: f_pre = C_{NAME.get(b) or KIND[group[b]]};   // {n}")
    return '\n'.join(o + ["      default: f_pre = C_UND;", '    endcase', '  endfunction', 'endpackage']) + '\n'
def ch():                        # エミュレータの解読表
    ops = list(dict.fromkeys(t[1] for t in T))
    num = {n: 'O_' + n.replace('.', '_').upper() for n in ops}
    o = ['// 自動生成 (python3 isa/isa.py)。手で直さない', 'enum { O_UND, ' + ', '.join(num.values()) + ' };',
         'static const char *const op_name[] = { "und", ' + ', '.join(f'"{n}"' for n in ops) + ' };',
         'static const struct { unsigned mask, val; unsigned char op; } op_tab[] = {']
    for n, m, v in V:
        b = n if n in num else n.split('.')[0]
        o.append(f'  {{ {m:#010x}, {v:#010x}, {num[b]} }},   // {n}')
    return '\n'.join(o + ['};']) + '\n'
def bits(f):
    out = []
    for m in re.finditer(r'(w+|d+|a+|b+|i+|n+|s|z+|[01]+)', f):
        c = m.group(0); k = c[0]
        out.append(c if k in '01' else {'w': '幅', 'd': 'rd', 'a': 'ra', 'b': 'rb', 'i': f'imm{len(c)}', 'n': f'n{len(c)}', 's': 's', 'z': '元'}[k])
    return ' '.join(out)
def tables():
    o = []
    for g in dict.fromkeys(t[0] for t in T):
        o += [f'\n### {g}\n', '| 書き方 | 幅 | はたらき | 符号 (上の桁から) |', '|---|---|---|---|']
        for t in T:
            if t[0] == g: o.append(f'| `{t[2]}` | {" ".join(t[4]) or "—"} | {t[5]} | `{bits(t[3])}` |')
    o += ['\n### 取っておく場所\n', '| 符号 | 使い道 |', '|---|---|'] + [f'| `{p[:4]} …{"" if p[4:].strip("-") == "" else " " + p[24:28] + " …"}` | {w} |' for p, w in RES]
    return '\n'.join(o) + '\n'
def put(p, t):                                  # 中身が変わったときだけ書く (時刻が変わると、回路の作り直しが走るため)
    if not os.path.exists(p) or open(p).read() != t: open(p, 'w').write(t)
if __name__ == '__main__':
    r = check()
    p = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'docs', 'isa.md')
    if os.path.exists(p):
        s = open(p).read(); a, b = '<!-- 表ここから -->', '<!-- 表ここまで -->'
        i, j = s.index(a) + len(a), s.index(b); put(p, s[:i] + '\n' + tables() + s[j:])
    put(os.path.join(os.path.dirname(p), '..', 'rtl', 'dec_pkg.sv'), sv())
    put(os.path.join(os.path.dirname(p), '..', 'emu', 'ops.h'), ch())
    print(f'OK: {len(T)} 種類、幅を分けて {len(V)} 命令。重なりなし。全部0と全部1は未実装。でたらめな語が命令に当たる割合 {r:.0%}')
