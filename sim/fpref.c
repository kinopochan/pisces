// fpref.c -- 試験台から fp.h を呼ぶ口
#include "../emu/fp.h"
#ifdef __cplusplus
extern "C"
#endif
unsigned int fpref(int f, unsigned int a, unsigned int b, unsigned int c) { return fp_op(f, a, b, c); }
#ifdef __cplusplus
extern "C"
#endif
unsigned long long fprefd(int f, unsigned long long a, unsigned long long b, unsigned long long c) { return f == 0x24 ? fd_widen(a) : f == 0x25 ? fd_narrow(a) : fp_opd(f, a, b, c); }
