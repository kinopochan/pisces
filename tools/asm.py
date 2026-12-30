# asm.py -- 命令を組み立てる小さな道具。命令の形は docs/isa.md。出した語が命令の表 (isa/isa.py) にあるかを毎回確かめる
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'isa'))
import isa
class Asm:
    def __init__(s, size=32768): s.m = bytearray(size); s.pc = 0; s.lab = {}; s.fix = []; s.chk = []
    def org(s, a): s.pc = a
    def label(s, n): assert n not in s.lab, n; s.lab[n] = s.pc
    def w(s, v):
        assert s.m[s.pc:s.pc+4] == bytes(4), f'重なり {s.pc:#x}'
        s.m[s.pc:s.pc+4] = (v & 0xffffffff).to_bytes(4, 'little'); s.pc += 4
    def i(s, v): s.chk.append((s.pc, v)); s.w(v)
    def data(s, b): s.m[s.pc:s.pc+len(b)] = b; s.pc += len(b)
    def align(s, n): s.pc = -(-s.pc // n) * n
    # 計算。ew = 0..3 (8/16/32/64bit)
    def r(s, f, rd, ra, rb=0, ew=0): s.i(ew << 26 | rd << 20 | ra << 14 | rb << 8 | f)
    def imm(s, op, rd, ra, i, ew=3): assert -8192 <= i < 8192; s.i(op << 28 | ew << 26 | rd << 20 | ra << 14 | i & 0x3fff)
    def addi(s, rd, ra, i, ew=3): s.imm(8, rd, ra, i, ew)
    def andi(s, rd, ra, i, ew=3): s.imm(10, rd, ra, i, ew)
    def ori(s, rd, ra, i, ew=3): s.imm(11, rd, ra, i, ew)
    def xori(s, rd, ra, i, ew=3): s.imm(12, rd, ra, i, ew)
    def shli(s, rd, ra, n, ew=3): s.imm(9, rd, ra, 1 << 12 | n, ew)
    def shri(s, rd, ra, n, ew=3): s.imm(9, rd, ra, (2 << 12 | n) - (1 << 14), ew)
    def li(s, rd, i, ew=3): assert -1 << 19 <= i < 1 << 19; s.i(13 << 28 | ew << 26 | rd << 20 | i & 0xfffff)
    def mv(s, rd, ra): s.ori(rd, ra, 0)
    def add(s, rd, ra, rb, ew=3): s.r(0x01, rd, ra, rb, ew)
    def sub(s, rd, ra, rb, ew=3): s.r(0x02, rd, ra, rb, ew)
    def and_(s, rd, ra, rb): s.r(0x04, rd, ra, rb)
    def or_(s, rd, ra, rb): s.r(0x05, rd, ra, rb)
    def xor(s, rd, ra, rb): s.r(0x06, rd, ra, rb)
    def cmpeq(s, rd, ra, rb, ew=3): s.r(0x10, rd, ra, rb, ew)
    def sel(s, rd, ra, rb): s.r(0x17, rd, ra, rb)                # rd のビットが1なら ra、0なら rb
    def shuf(s, rd, ra, idx): s.r(0x18, rd, ra, idx)
    def divu(s, rd, ra, rb, ew=3): s.r(0x40, rd, ra, rb, ew)
    def remu(s, rd, ra, rb, ew=3): s.r(0x42, rd, ra, rb, ew)
    # メモリ。sz = 0..4 (1/2/4/8/16バイト)
    def mem(s, st, sz, r, ra, i): assert -2048 <= i < 2048; s.i((4 | st) << 28 | (sz & 3) << 26 | r << 20 | ra << 14 | (sz >> 2) << 13 | i & 0xfff)
    def ld(s, sz, rd, ra, i=0): s.mem(0, sz, rd, ra, i)
    def st(s, sz, r, ra, i=0): s.mem(1, sz, r, ra, i)
    def cas(s, rd, rb, ra, ew=2): s.i(3 << 28 | ew << 26 | rd << 20 | ra << 14 | rb << 8)      # (ra) == rb なら (ra) = rd。rd = 前の値
    # 分岐と特殊
    def br(s, v, t): s.fix.append((s.pc, t)); s.i(v)
    def bz(s, ra, t, ew=3): s.br(6 << 28 | ew << 26 | ra << 14, t)
    def bnz(s, ra, t, ew=3): s.br(7 << 28 | ew << 26 | ra << 14, t)
    def jmp(s, t): s.br(0xf << 28, t)
    def call(s, rd, t): s.br(0xf << 28 | 1 << 26 | rd << 20, t)
    def jr(s, ra): s.i(0xf << 28 | 2 << 26 | ra << 14)
    def trap(s, n): s.i(2 << 28 | n << 8 | 1)
    def rte(s): s.i(2 << 28 | 2)
    def mfs(s, rd, n): s.i(2 << 28 | rd << 20 | n << 8 | 3)
    def mts(s, n, ra): s.i(2 << 28 | ra << 14 | n << 8 | 4)
    def save(s, path):
        for pc, v in s.chk: assert len(isa.decode(v)) == 1, f'{pc:#x}: {v:#x} は命令の表にない'
        for a, t in s.fix:
            d = (s.lab[t] - a) // 4; assert -(1 << 19) <= d < 1 << 19
            v = int.from_bytes(s.m[a:a+4], 'little')
            v |= (d >> 14 & 63) << 20 | d & 0x3fff if v >> 28 in (6, 7) else d & 0xfffff
            s.m[a:a+4] = v.to_bytes(4, 'little')
        open(path, 'w').write(''.join(f"{int.from_bytes(s.m[i:i+4], 'little'):08x}\n" for i in range(0, len(s.m), 4)))
