# smp.py 出力.mem 回数 -- 2つ以上の CPU で走らせる試験。番号は I/O +0 から読む
#   +0x00 錠 (cas.w)、+0x10 錠で守る数、+0x20 錠の中にいる CPU の印、+0x30 錠なしで cas.d だけで足す数、+0x40 cas.w の数 (となりの4バイトは、ふつうのストアで別の CPU が書く)
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools'))
from asm import Asm
a = Asm(); N = int(sys.argv[2]); W, IO, ME, C, ONE, BAD = 10, 11, 12, 13, 14, 15
a.li(0, 0); a.li(1, 5); a.shli(W, 1, 37); a.li(1, 1); a.shli(IO, 1, 39)
a.ld(3, ME, IO); a.addi(ME, ME, 1)                      # 1, 2, ..
a.li(C, N); a.li(ONE, 1); a.li(BAD, 0)
def pause(l, m):                                         # でたらめな寄り道 (I/O +0x20 は乱数)。CPU どうしの歩調が揃うと、間に入る場面が出ない
    a.ld(3, 22, IO, 0x20); a.andi(22, 22, m); a.addi(22, 22, 1); a.label(l); a.addi(22, 22, -1); a.bnz(22, l)
a.label('loop'); pause('p1', 63)
a.label('get'); a.mv(20, ONE); a.cas(20, 0, W, 2); a.bnz(20, 'get')
a.st(3, ME, W, 0x20); a.ld(3, 21, W, 0x10); a.addi(21, 21, 1)
pause('d', 7)
a.st(3, 21, W, 0x10); a.ld(3, 23, W, 0x20); a.sub(23, 23, ME); a.or_(BAD, BAD, 23)
a.li(20, 0); a.cas(20, ONE, W, 2); a.xor(20, 20, ONE); a.or_(BAD, BAD, 20)      # 錠を返すのも cas (前の値は 1 のはず)。fence は要らない
pause('p2', 31); a.addi(1, W, 0x30); a.ld(3, 24, 1); a.label('t2'); a.addi(25, 24, 1); a.mv(26, 25); a.cas(26, 24, 1, 3)
a.sub(27, 26, 24); a.mv(24, 26); a.bnz(27, 't2')
pause('p3', 31); a.addi(1, W, 0x40); a.st(2, C, W, 0x44); a.ld(2, 24, 1); a.label('t3'); a.addi(25, 24, 1); a.mv(26, 25); a.cas(26, 24, 1, 2)
a.sub(27, 26, 24); a.mv(24, 26); a.bnz(27, 't3', 2)
a.addi(C, C, -1); a.bnz(C, 'loop')
a.st(3, BAD, IO, 0x10)
a.label('end'); a.jmp('end')
a.save(sys.argv[1])
