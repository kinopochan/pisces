#!/usr/bin/env python3
"""hello.py [out.mem] -- 小さな見本: 文字を出し、割り算で10進に直し、16バイトをまとめて比べる
A small sample: prints text, converts numbers with the slow-but-present divider, and handles 16 bytes at a time."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools'))
from asm import Asm
a = Asm(); IO, SP, RET, ARG, T, U, V = 63, 1, 2, 4, 12, 13, 14
a.org(0); a.jmp('start')
a.org(64); a.li(T, 1); a.shli(T, T, 39); a.li(U, 1); a.st(0, U, T, 0x10); a.label('dead'); a.jmp('dead')      # 例外 1 = 未実装命令。終了コード 1
a.org(0x800); a.label('start')
a.xor(0, 0, 0)                                   # r0 は約束で 0。回路は特別扱いしないので、はじめに自分で書く
a.li(IO, 1); a.shli(IO, IO, 39)                  # 番地の [39:38] が 10 なら I/O
a.li(ARG, 0x1000); a.call(RET, 'puts')

# フィボナッチ数: 覚えの列を作りながら、10進で出す
a.li(20, 0); a.li(21, 1); a.li(22, 20)
a.label('fib'); a.mv(ARG, 20); a.call(RET, 'putn'); a.li(T, 32); a.st(0, T, IO)
a.add(23, 20, 21); a.mv(20, 21); a.mv(21, 23); a.addi(22, 22, -1); a.bnz(22, 'fib')
a.li(T, 10); a.st(0, T, IO)

# 一口で: 0x1100 の16文字のうち '-' の所だけを、まとめて '*' に替える (分岐なし)
a.li(T, 0x1100); a.ld(4, 24, T); a.li(25, ord('-'), 0); a.li(26, ord('*'), 0)
a.cmpeq(27, 24, 25, 0); a.sel(27, 26, 24); a.st(4, 27, T)
a.li(ARG, 0x1100); a.call(RET, 'puts')
a.st(0, 0, IO, 0x10); a.label('end'); a.jmp('end')

a.label('puts'); a.ld(0, T, ARG); a.bz(T, 'putse'); a.st(0, T, IO); a.addi(ARG, ARG, 1); a.jmp('puts')
a.label('putse'); a.jr(RET)
a.label('putn'); a.li(U, 10); a.li(SP, 0x2000)   # 下の桁から積んで、逆に出す
a.label('pn1'); a.remu(T, ARG, U, 2); a.divu(ARG, ARG, U, 2); a.addi(T, T, 48); a.addi(SP, SP, -1); a.st(0, T, SP); a.bnz(ARG, 'pn1', 2)
a.li(V, 0x2000); a.label('pn2'); a.ld(0, T, SP); a.st(0, T, IO); a.addi(SP, SP, 1); a.xor(T, SP, V); a.bnz(T, 'pn2')
a.jr(RET)
a.org(0x1000); a.data(b'Hello from Pisces!\n\0')
a.org(0x1100); a.data(b'--16 at a time--\n\0')
a.save(sys.argv[1] if len(sys.argv) > 1 else 'hello.mem')
