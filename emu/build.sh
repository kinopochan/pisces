#!/bin/bash
# build.sh -- 命令の表から解読表などを作り直し、エミュレータ (emu/emu) を作る
cd "$(dirname "$0")" && python3 -B ../isa/isa.py && python3 -B ../isa/ftab.py && gcc -O2 -fno-strict-aliasing -fwrapv -Wall -Wno-implicit-fallthrough -Wno-maybe-uninitialized -ffp-contract=off emu.c -o emu -lm
