#!/bin/bash
# run.sh [core|fpu|emu|smp|hello ...] | prog FILE.mem -- tests, run in parallel. Needs Verilator 5, gcc, python3. 試験。何も書かなければ全部
#   core   でたらめなプログラムを走らせ、試験台の中の手本と1命令ずつ照合 (割り込み、キャッシュ外れ、自己書き換え、cas も混ぜる)
#   fpu    小数の回路を PC の小数と照合 (emu/fp.h)
#   emu    エミュレータを、core の試験の足跡と照合
#   smp    2〜4 個の CPU が共有 RAM の錠を取り合う。LOCK を無視すると失敗することも確かめる
#   hello  examples/hello.py を、エミュレータと回路の両方で走らせて比べる
W=$PWD; cd "$(dirname "$0")/.."; R=$PWD; B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
RTL="rtl/simd_lane.sv rtl/dec_pkg.sv rtl/ftab_pkg.sv rtl/fpu.sv rtl/fpu64.sv rtl/int_core.sv"
V="verilator --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-TIMESCALEMOD -CFLAGS -ffp-contract=off"
build() { mkdir -p $B/$1; $V --top-module $2 "${@:3}" --Mdir $B/$1 > $B/$1.log 2>&1 || { echo "FAIL $1: build"; grep -A4 '%Error' $B/$1.log | head -20; return 1; }; }
show() { local n=$1; shift; "$@" 2>&1 | grep -E 'ERROR|PASS|FAIL' | (head -4; tail -1) | cut -c1-170 | sed "s/^/$n: /"; [ ${PIPESTATUS[1]} = 0 ] || echo "$n: FAIL (no result)"; }
core() { for s in 1 2 3; do (build core$s tb_int_core -GSEED=$s $RTL sim/tb_int_core.sv $R/sim/fpref.c && show core$s timeout 900 $B/core$s/Vtb_int_core) & done; wait; }
fpu()  { for t in tb_fpu tb_fpu64; do (build $t $t -O3 -GN=${N:-1500000} rtl/ftab_pkg.sv rtl/fpu.sv rtl/fpu64.sv sim/$t.sv $R/sim/fpref.c && for s in 1 2 3 4; do show $t.$s $B/$t/V$t +seed=$s & done; wait) & done; wait; }
emu()  { for s in 12 13 14; do (build emu$s tb_int_core -GPROGS=120 -GDECN=1000 -GSEED=$s '-GDUMP="trace.txt"' $RTL sim/tb_int_core.sv $R/sim/fpref.c && cd $B/emu$s && show emu$s.rtl ./Vtb_int_core && show emu$s.emu $R/emu/emu -c trace.txt) & done; wait; }
smp()  { python3 -B sim/smp.py $B/smp.mem 2000 || return
  one() { build smp$1$2$3 tb_smp -GNC=$1 -GNOLOCK=$2 -GSEED=$3 -GCNT=2000 "-GPROG=\"$B/smp.mem\"" $RTL sim/shared_ram.sv sim/tb_smp.sv || return
    if [ $2 = 0 ]; then show smp$1.$3 timeout 600 $B/smp$1$2$3/Vtb_smp
    elif timeout 600 $B/smp$1$2$3/Vtb_smp | grep -q ^FAIL; then echo "smp$1.$3: PASS (ignoring LOCK is caught, as it should be)"; else echo "smp$1.$3: FAIL ignoring LOCK was not caught"; fi; }
  one 2 0 1 & one 3 0 3 & one 4 0 4 & one 2 1 1 & wait; }
hello() { python3 -B examples/hello.py $B/h.mem && build hello tb_run $RTL sim/tb_run.sv || return
  emu/emu $B/h.mem | tee $B/h.emu; $B/hello/Vtb_run +prog=$B/h.mem > $B/h.rtl; grep -e '^-- ' $B/h.rtl
  if cmp -s $B/h.emu <(grep -v -e '^-- ' -e '^- ' $B/h.rtl); then echo "hello: PASS (emulator and RTL agree)"; else echo "hello: FAIL"; cat $B/h.rtl; fi; }
if [ "$1" = prog ]; then f=$(cd "$W"; realpath "$2") && build prog tb_run -O3 $RTL sim/tb_run.sv && $B/prog/Vtb_run +prog="$f"; exit; fi      # プログラム1本を回路で走らせる
emu/build.sh || exit 1
for t in ${*:-core fpu emu smp hello}; do $t & done | tee $B/all; wait
! grep -q FAIL $B/all && grep -q PASS $B/all
