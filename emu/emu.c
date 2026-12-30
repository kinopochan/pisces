// emu.c -- Pisces のエミュレータ (docs/isa.md)。1命令ずつ順に実行する。キャッシュと待ち時間は真似しない
//   emu プログラム.mem [-n 命令数] [-t]    .mem は1行に32bitの16進。番地 0 に置き、0 から走る。-t: 命令ごとの足跡を出す
//   emu -b 中身.bin ...                     生のバイト列を番地 0 に置く
//   emu -c 足跡.txt                         回路の試験台 (tb_int_core の DUMP) の足跡と、1命令ずつ照合する
// I/O は、この番地だけの約束 (CPU の仕様ではない。sim/tb_run.sv も同じ): +0x00 に書くと1文字出す / +0x10 に書くと終わる (下 8bit が終了コード) / +0x20 を読むと、走り出してからの命令数 (回路ではサイクル数)
// 終わり: 上の番地へ書いた / 自分自身へ跳んだ (止まった、とみなす。コード 125) / 命令数の上限 (124)
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include "ops.h"
#include "fp.h"
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64; typedef unsigned __int128 u128;
typedef int8_t s8; typedef int16_t s16; typedef int32_t s32; typedef int64_t s64; typedef __int128 s128;
typedef union { u8 b[16]; u16 h[8]; u32 w[4]; u64 d[2]; s8 sb[16]; s16 sh[8]; s32 sw[4]; s64 sd[2]; } reg;
#define A40 0xffffffffffull

static reg r[64];
static u64 pc, steps, vbr, epc[16];
static u8 ctx = 14, prev[16], cause[16];
static u32 insn[16];
static u8 *mem, *vram;                      // メモリ 256MB と、VRAM の番地 ([39:38] = 11) に置いた 1MB
static int check, exited, code;

// ---- メモリ
#define CT 0x5a5a5aull                      // 照合のとき: 番地 0、T、T+1 の3か所に 32KB ずつ (tb_int_core.sv の mi)
static void die(const char *f, ...) { va_list a; va_start(a, f); fprintf(stderr, "emu: "); vfprintf(stderr, f, a); fprintf(stderr, " (pc %010llx, %llu 命令目)\n", (unsigned long long)pc, (unsigned long long)steps); exit(2); }
static u8 *at(u64 a) {
  if (a >> 38 == 3) return check ? mem + 65536 + (a & 32767) : vram + (a & 0xfffff);
  if (!check) return mem + (a & 0xfffffff);
  u64 h = a >> 15;
  if (h == 0) return mem + a;
  if (h == CT || h == CT + 1) return mem + (h - CT + 1) * 32768 + (a & 32767);
  die("照合: 範囲外の番地 %llx", (unsigned long long)a); return 0;
}
static u32 ior; static struct { u64 a; u32 be; reg d; int on; } iow;
static u64 io_read(u64 a) {
  if (check) { u32 n = ior++; return (u64)((u32)a ^ 0x5a5a1234u) << 32 | (u32)(n * 2654435761u); }
  return (a & 0xff) == 0x20 ? steps : 0;
}
// I/O への cas の相手。照合のときだけ中身がある
static u8 wmem[8192];
static u8 *win(u64 a) { return check ? wmem + ((a >> 37 & 1) << 12 | (a & 4095)) : 0; }
static void io_write(u64 a, const u8 *p, u32 be, int n) {    // a は揃えてある。be は n バイトのうち書く所
  if (check) {
    iow.on = 1; iow.a = a; iow.be = 0; memset(&iow.d, 0, 16);
    for (int i = 0; i < n; i++) { iow.be |= (be >> i & 1) << ((a & 15) + i); iow.d.b[(a & 15) + i] = p[i]; }
    return;
  }
  if (a >> 38 == 3) { for (int i = 0; i < n; i++) if (be >> i & 1) vram[(a & 0xfffff) + i] = p[i]; }
  else if ((a & 0xff) == 0x00) putchar(p[0]);
  else if ((a & 0xff) == 0x10) { exited = 1; code = p[0]; }
}

// ---- 解読: 表を引いた結果を、命令語ごとに覚えておく
static struct { u32 w; u8 op; } dc[65536];
static inline int decode(u32 w) {
  u32 h = (w * 2654435761u) >> 16;
  if (dc[h].w == w) return dc[h].op;
  int op = O_UND;
  for (unsigned k = 0; k < sizeof op_tab / sizeof *op_tab; k++) if ((w & op_tab[k].mask) == op_tab[k].val) { op = op_tab[k].op; break; }
  dc[h].w = w; dc[h].op = op; return op;
}

#define EL(e) switch (ew) { case 0: for (int k = 0; k < 16; k++) { e(b, sb, 8) } break; case 1: for (int k = 0; k < 8; k++) { e(h, sh, 16) } break; \
                            case 2: for (int k = 0; k < 4; k++) { e(w, sw, 32) } break; default: for (int k = 0; k < 2; k++) { e(d, sd, 64) } }
static reg rep(s64 v, int ew) { reg z; 
#define E(f, sf, n) z.f[k] = v;
  EL(E)
#undef E
  return z; }
static u64 divide(int op, int ew, u64 a, u64 b) {
  int n = 8 << ew, sg = op == O_DIVS || op == O_REMS, rem = op == O_REMU || op == O_REMS;
  u64 m = n == 64 ? ~0ull : (1ull << n) - 1;
  a &= m; b &= m;
  if (b == 0) return rem ? a : m;
  if (!sg) return rem ? a % b : a / b;
  s64 x = (s64)(a << (64 - n)) >> (64 - n), y = (s64)(b << (64 - n)) >> (64 - n);
  if (y == -1) return rem ? 0 : -(u64)x & m;
  return (rem ? x % y : x / y) & m;
}
static void except(int num, u64 ret, u32 w, int nc) {
  epc[nc] = ret; prev[nc] = ctx; cause[nc] = num; insn[nc] = w; ctx = nc; pc = (vbr + num * 64) & A40;
}

static void step(void) {
  u32 w; memcpy(&w, at(pc), 4);
  int op = decode(w), ew = w >> 26 & 3, rd = w >> 20 & 63, n = w & 63;
  reg a = r[w >> 14 & 63], b = r[w >> 8 & 63], c = r[rd], z;
  s64 i12 = (s32)(w << 20) >> 20, i14 = (s32)(w << 18) >> 18, i20 = (s32)(w << 12) >> 12;
  u64 next = (pc + 4) & A40, ad;
  int sh, sz;
  steps++;
#define BIN(x) for (int k = 0; k < 2; k++) z.d[k] = (x); break;
#define UN(name, x) case name: EL(x) break;
  switch (op) {
#define E(f, sf, n) z.f[k] = a.f[k] + b.f[k];
    UN(O_ADD, E)
#undef E
#define E(f, sf, n) z.f[k] = a.f[k] - b.f[k];
    UN(O_SUB, E)
#undef E
    case O_AND:  BIN(a.d[k] & b.d[k])
    case O_OR:   BIN(a.d[k] | b.d[k])
    case O_XOR:  BIN(a.d[k] ^ b.d[k])
    case O_ANDN: BIN(a.d[k] & ~b.d[k])
    case O_SEL:  BIN((c.d[k] & a.d[k]) | (~c.d[k] & b.d[k]))
    case O_ADDI: b = rep(i14, ew);
#define E(f, sf, n) z.f[k] = a.f[k] + b.f[k];
      EL(E) break;
#undef E
    case O_ANDI: b = rep(i14, ew); BIN(a.d[k] & b.d[k])
    case O_ORI:  b = rep(i14, ew); BIN(a.d[k] | b.d[k])
    case O_XORI: b = rep(i14, ew); BIN(a.d[k] ^ b.d[k])
    case O_LI:   z = rep(i20, ew); break;
    case O_LIH:  z = rep(i20 * 4096, 3); break;
    case O_LIPC: z.d[0] = (pc + i20 * 4) & A40; z.d[1] = 0; break;
    case O_SHL: n = b.b[0]; case O_SHLI: sh = n & ((8 << ew) - 1);
#define E(f, sf, n) z.f[k] = (u64)a.f[k] << sh;
      EL(E) break;
#undef E
    case O_SHR: n = b.b[0]; case O_SHRI: sh = n & ((8 << ew) - 1);
#define E(f, sf, n) z.f[k] = a.f[k] >> sh;
      EL(E) break;
#undef E
    case O_SAR: n = b.b[0]; case O_SARI: sh = n & ((8 << ew) - 1);
#define E(f, sf, n) z.f[k] = a.sf[k] >> sh;
      EL(E) break;
#undef E
    case O_EXT: {
      int t = 64 - (8 << (w >> 3 & 3)), s = w >> 5 & 1;
#define E(f, sf, n) z.f[k] = s ? (u64)((s64)((u64)a.f[k] << t) >> t) : (u64)a.f[k] << t >> t;
      EL(E) break;
#undef E
    }
#define E(f, sf, n) z.f[k] = (u128)a.f[k] * b.f[k];
    UN(O_MUL, E)
#undef E
#define E(f, sf, n) z.f[k] = (u128)a.f[k] * b.f[k] >> n;
    UN(O_MULHU, E)
#undef E
#define E(f, sf, n) z.f[k] = (s128)a.sf[k] * b.sf[k] >> n;
    UN(O_MULHS, E)
#undef E
    case O_DIVU: case O_DIVS: case O_REMU: case O_REMS: z.d[0] = divide(op, ew, a.d[0], b.d[0]); z.d[1] = 0; break;
#define E(f, sf, n) z.f[k] = -(a.f[k] == b.f[k]);
    UN(O_CMPEQ, E)
#undef E
#define E(f, sf, n) z.f[k] = -(a.sf[k] > b.sf[k]);
    UN(O_CMPGT, E)
#undef E
#define E(f, sf, n) z.f[k] = -(a.f[k] > b.f[k]);
    UN(O_CMPGTU, E)
#undef E
#define E(f, sf, n) z.f[k] = a.sf[k] < b.sf[k] ? a.f[k] : b.f[k];
    UN(O_MINS, E)
#undef E
#define E(f, sf, n) z.f[k] = a.sf[k] > b.sf[k] ? a.f[k] : b.f[k];
    UN(O_MAXS, E)
#undef E
#define E(f, sf, n) z.f[k] = a.f[k] < b.f[k] ? a.f[k] : b.f[k];
    UN(O_MINU, E)
#undef E
#define E(f, sf, n) z.f[k] = a.f[k] > b.f[k] ? a.f[k] : b.f[k];
    UN(O_MAXU, E)
#undef E
    case O_SHUF:  for (int k = 0; k < 16; k++) z.b[k] = b.b[k] & 128 ? 0 : a.b[b.b[k] & 15]; break;
    case O_SHUF2: for (int k = 0; k < 16; k++) z.b[k] = b.b[k] & 128 ? 0 : b.b[k] & 16 ? a.b[b.b[k] & 15] : c.b[b.b[k] & 15]; break;
    case O_ALGN:  for (int k = 0; k < 16; k++) { int j = k + (w & 15); z.b[k] = j < 16 ? a.b[j] : b.b[j - 16]; } break;
#define E(f, sf, n) z.f[k] = a.f[0];
    UN(O_SPLAT, E)
#undef E
    case O_MSK: { u32 m = 0;
#define E(f, sf, n) m |= (u32)(a.sf[k] < 0) << k;
      EL(E) z.d[0] = m; z.d[1] = 0; break; }
#undef E
#define E(f, sf, n) z.f[k] = a.f[k] ? __builtin_clzll(a.f[k]) - (64 - n) : n;
    UN(O_CLZ, E)
#undef E
#define E(f, sf, n) z.f[k] = a.f[k] ? __builtin_ctzll(a.f[k]) : n;
    UN(O_CTZ, E)
#undef E
#define SAT(f, n, x) { s32 t = (x); s32 hi = (1 << (n - 1)) - 1; z.f[k] = t > hi ? hi : t < ~hi ? ~hi : t; }
#define E2(e) if (ew) for (int k = 0; k < 8; k++) { e(h, sh, 16) } else for (int k = 0; k < 16; k++) { e(b, sb, 8) } break;
#define E(f, sf, n) SAT(f, n, a.sf[k] + b.sf[k])
    case O_ADDSS: E2(E)
#undef E
#define E(f, sf, n) SAT(f, n, a.sf[k] - b.sf[k])
    case O_SUBSS: E2(E)
#undef E
#define E(f, sf, n) { u32 t = a.f[k] + b.f[k]; z.f[k] = t >> n ? ~0 : t; }
    case O_ADDUS: E2(E)
#undef E
#define E(f, sf, n) z.f[k] = a.f[k] > b.f[k] ? a.f[k] - b.f[k] : 0;
    case O_SUBUS: E2(E)
#undef E
#define E(f, sf, n) z.f[k] = (a.f[k] + b.f[k] + 1) >> 1;
    case O_AVGU: E2(E)
#undef E
    case O_LD: case O_LDS: case O_LD_Q:
      sz = op == O_LD_Q ? 16 : 1 << ew; ad = (a.d[0] + i12) & A40 & -(u64)sz;
      z.d[0] = z.d[1] = 0;
      if (ad >> 38 == 2) z.d[0] = io_read(ad);
      else { memcpy(&z, at(ad), sz); if (op == O_LDS) z.sd[0] = (s64)(z.d[0] << (64 - 8 * sz)) >> (64 - 8 * sz); }
      break;
    case O_CAS: {
      u8 *p; u64 v = 0;
      sz = 1 << ew; ad = a.d[0] & A40 & -(u64)sz; p = ad >> 38 == 2 ? win(ad) : at(ad);
      if (p) memcpy(&v, p, sz);
      if (p && !memcmp(p, &b, sz)) { if (ad >> 38 == 3) io_write(ad, c.b, 0xffff, sz); if (ad >> 38 != 3 || check) memcpy(p, &c, sz); }
      z.d[0] = v; z.d[1] = 0; break;
    }
    case O_ST: case O_ST_Q:
      sz = op == O_ST_Q ? 16 : 1 << ew; ad = (a.d[0] + i12) & A40 & -(u64)sz;
      if (ad >> 39) io_write(ad, c.b, 0xffff, sz);
      if (!(ad >> 39) || (check && ad >> 38 == 3)) memcpy(at(ad), &c, sz);
      goto nowr;
    case O_STM: {
      u32 be = 0; u8 *p;
      ad = (a.d[0] + (s64)(s8)w * 16) & A40 & -16ull;
      for (int k = 0; k < 16; k++) be |= (b.b[k] >> 7) << k;
      if (ad >> 39) io_write(ad, c.b, be, 16);
      if (!(ad >> 39) || (check && ad >> 38 == 3)) { p = at(ad); for (int k = 0; k < 16; k++) if (be >> k & 1) p[k] = c.b[k]; }
      goto nowr;
    }
    case O_BZ: case O_BNZ: {
      u64 v = ew == 3 ? a.d[0] : a.d[0] & ((1ull << (8 << ew)) - 1);
      s64 off = (s32)((rd << 14 | (w & 0x3fff)) << 12) >> 12;
      if ((v == 0) == (op == O_BZ)) next = (pc + off * 4) & A40;
      goto nowr;
    }
    case O_J: if (i20 == 0 && !check) { exited = 1; code = 125; }
      next = (pc + i20 * 4) & A40; goto nowr;
    case O_FENCE: case O_FENCE_I: goto nowr;
    case O_CALL: z.d[0] = next; z.d[1] = 0; next = (pc + i20 * 4) & A40; break;
    case O_JR: next = (a.d[0] + i12) & A40 & ~3ull; goto nowr;
    case O_CALLR: z.d[0] = next; z.d[1] = 0; next = (a.d[0] + i12) & A40 & ~3ull; break;
    case O_TRAP: except(16 + (w >> 8 & 15), next, w, ctx | 1); return;
    case O_RTE: pc = epc[ctx]; ctx = prev[ctx]; return;
    case O_MFS: z.d[1] = 0;
      switch (w >> 8 & 7) { case 0: z.d[0] = vbr; break; case 1: z.d[0] = ctx; break; case 2: z.d[0] = epc[ctx]; break; case 3: z.d[0] = prev[ctx]; break;
                            case 4: z.d[0] = cause[ctx]; break; default: z.d[0] = insn[ctx]; } break;
    case O_MTS:
      switch (w >> 8 & 7) { case 0: vbr = a.d[0] & A40 & ~2047ull; break; case 1: ctx = a.d[0] & 15; break; case 2: epc[ctx] = a.d[0] & A40 & ~3ull; break; case 3: prev[ctx] = a.d[0] & 15; break; }
      goto nowr;
    case O_FWIDEN: z.d[0] = fd_widen(a.w[0]); z.d[1] = fd_widen(a.w[1]); break;
    case O_FNARROW: z.w[0] = fd_narrow(a.d[0]); z.w[1] = fd_narrow(a.d[1]); z.d[1] = 0; break;
    case O_FDIV: case O_FSQRT: z.d[0] = w >> 26 & 1 ? fp_opd(w & 255, a.d[0], b.d[0], 0) : fp_op(w & 255, a.w[0], b.w[0], 0); z.d[1] = 0; break;
    case O_FADD: case O_FSUB: case O_FMUL: case O_FMA: case O_FNMA: case O_FMS: case O_FNEG: case O_FABS: case O_FCMPEQ: case O_FCMPGT: case O_FCMPGE: case O_FMIN: case O_FMAX:
    case O_ITOF: case O_UTOF: case O_FTOI: case O_FTOU: case O_FRNDN: case O_FRNDZ: case O_FFLOOR: case O_FCEIL: case O_FRCPE: case O_FRSQE:
      if (w >> 26 & 1) for (int k = 0; k < 2; k++) z.d[k] = fp_opd(w & 255, a.d[k], b.d[k], c.d[k]);
      else for (int k = 0; k < 4; k++) z.w[k] = fp_op(w & 255, a.w[k], b.w[k], c.w[k]);
      break;
    default: except(1, pc, w, ctx | 1); return;
  }
  r[rd] = z;
nowr:
  pc = next;
}

// ---- 照合
static int checker(const char *path) {
  FILE *f = fopen(path, "r"); char l[256]; long n = 0, runs = 0; int bad = 0;
  if (!f) die("%s が開けない", path);
  check = 1; mem = malloc(98304);
  while (fgets(l, sizeof l, f) && bad < 5) {
    unsigned k, c, w, rd; unsigned long long hi, lo, p;
    if (l[0] == 'R' && sscanf(l, "R %x %16llx%16llx", &k, &hi, &lo) == 3) { r[k].d[0] = lo; r[k].d[1] = hi; pc = 0; ctx = 14; ior = 0; iow.on = 0; if (k == 0) { runs++; for (int j = 0; j < 8192; j++) wmem[j] = j * 37 + 11; } }
    else if (l[0] == 'M' && sscanf(l, "M %x %16llx%16llx", &k, &hi, &lo) == 3) { memcpy(mem + 16 * k, &(u64){lo}, 8); memcpy(mem + 16 * k + 8, &(u64){hi}, 8); }
    else if (l[0] == 'W' && sscanf(l, "W %llx %x %16llx%16llx", &p, &k, &hi, &lo) == 4) {     // 次の T の命令が出すはずの I/O への書き込み
      iow.on = 2; char t[256]; reg e; u64 ea = p; u32 eb = k; e.d[0] = lo; e.d[1] = hi;
      u64 p0 = pc;
      if (!fgets(t, sizeof t, f)) break;
      iow.on = 0; step(); n++;
      int ok = iow.on == 1 && iow.a == ea && iow.be == eb;
      for (int j = 0; j < 16; j++) if ((eb >> j & 1) && iow.d.b[j] != e.b[j]) ok = 0;
      if (!ok || sscanf(t, "T %llx", &p) != 1 || p != p0) { bad++; printf("違い: I/O への書き込み pc %llx\n", (unsigned long long)p0); }
      iow.on = 0;
    } else if (l[0] == 'T' && sscanf(l, "T %llx %x %x %x %16llx%16llx", &p, &c, &w, &rd, &hi, &lo) == 6) {
      u32 have; memcpy(&have, at(pc), 4);
      if (pc != p || ctx != c || have != w) { bad++; printf("違い: pc %llx ctx %x 命令 %08x / 正しくは %llx %x %08x\n", (unsigned long long)pc, ctx, have, p, c, w); }
      step(); n++;
      if (iow.on) { bad++; printf("違い: 余分な I/O への書き込み pc %llx\n", p); iow.on = 0; }
      if (rd != 255 && (r[rd].d[0] != lo || r[rd].d[1] != hi)) { bad++; printf("違い: pc %llx %s %08x r%u = %016llx%016llx / 正しくは %016llx%016llx\n", p, op_name[decode(w)], w, rd,
                                                                        (unsigned long long)r[rd].d[1], (unsigned long long)r[rd].d[0], hi, lo); }
    } else if (l[0] == 'F' && sscanf(l, "F %x %16llx%16llx", &k, &hi, &lo) == 3) {
      u64 x[2]; memcpy(x, mem + 16 * k, 16); if (x[0] != lo || x[1] != hi) { bad++; printf("違い: 終わりのメモリ %x\n", 16 * k); }
    } else if (l[0] != 'E') { bad++; printf("読めない行: %s", l); }
  }
  printf("%s: %ld 本 %ld 命令を照合\n", bad ? "FAIL" : "PASS", runs, n);
  return bad != 0 || n == 0;
}

int main(int argc, char **argv) {
  u64 limit = ~0ull; int trace = 0, bin = 0; const char *path = 0;
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "-c") && i + 1 < argc) return checker(argv[i + 1]);
    else if (!strcmp(argv[i], "-n") && i + 1 < argc) limit = strtoull(argv[++i], 0, 0);
    else if (!strcmp(argv[i], "-b")) bin = 1;
    else if (!strcmp(argv[i], "-t")) trace = 1;
    else path = argv[i];
  }
  FILE *f = path ? fopen(path, bin ? "rb" : "r") : 0;
  if (!f) { fprintf(stderr, "使い方: emu プログラム.mem [-b] [-n 命令数] [-t]  /  emu -c 足跡.txt\n"); return 2; }
  mem = calloc(1, (1 << 28) + 16); vram = calloc(1, (1 << 20) + 16);
  if (bin) { if (!fread(mem, 1, 1 << 28, f)) die("%s が空", path); }
  else { u32 w; for (u64 a = 0; a < 1 << 28 && fscanf(f, "%x", &w) == 1; a += 4) memcpy(mem + a, &w, 4); }
  fclose(f);
  while (!exited && steps < limit) {
    if (!trace) { step(); continue; }
    u32 w; memcpy(&w, at(pc), 4); u64 p = pc; int o = decode(w), rd = w >> 20 & 63; step();
    fprintf(stderr, "%06llx %08x %-6s r%-2d %016llx%016llx\n", (unsigned long long)p, w, op_name[o], rd, (unsigned long long)r[rd].d[1], (unsigned long long)r[rd].d[0]);
  }
  fflush(stdout);
  if (!exited) { fprintf(stderr, "emu: %llu 命令で打ち切り、pc %llx\n", (unsigned long long)steps, (unsigned long long)pc); return 124; }
  if (code == 125) fprintf(stderr, "emu: %llx で止まった (%llu 命令)\n", (unsigned long long)pc, (unsigned long long)steps);
  return code;
}
