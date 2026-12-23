/* SPDX-License-Identifier: MIT */
/* Classic memory-model litmus tests, each run many times with random timing and cache states.
 * Prints "name relaxed/total verdict". "relaxed" counts the outcome that sequential consistency
 * forbids. TSO allows it only for store buffering without fences (SB) and for R without fences.
 * PARAM bit 0 set: the core is built without a store buffer, so SB must not show it either. */
#include "../bench/smp.h"
#define ITER 400
#define NV 4
static line_t var[NV * 2];                      /* two sets of locations, used alternately */
static line_t res[4][4];
enum { T_SB, T_SBF, T_MP, T_LB, T_CORR, T_2P2W, T_WRC, T_IRIW, T_SBAMO, NT };
static const char *name[NT] = { "SB", "SB+fences", "MP", "LB", "CoRR", "2+2W", "WRC", "IRIW", "SB+amoswaps" };
static const uint8_t harts[NT] = { 2, 2, 2, 2, 2, 2, 3, 4, 2 };
static const uint8_t allowed[NT] = { 1, 0, 0, 0, 0, 0, 0, 0, 0 };

#define LD(p) ({ uint32_t r_; __asm__ volatile("lw %0, %1" : "=r"(r_) : "m"(*(p))); r_; })
#define ST(p, x) __asm__ volatile("sw %1, %0" : "=m"(*(p)) : "r"(x))
/* two accesses with nothing between them */
#define STLD(p, v, q) ({ uint32_t r_; __asm__ volatile("sw %3, %1\n lw %0, %2" : "=&r"(r_), "=m"(*(p)) : "m"(*(q)), "r"(v)); r_; })

static void body(int t, int h, volatile uint32_t *x, volatile uint32_t *y, line_t *r) {
    uint32_t a = 0, b = 0;
    if (h == 1 && (t == T_SB || t == T_SBF || t == T_SBAMO)) { volatile uint32_t *z = x; x = y; y = z; }
    switch (t) {
    case T_SB: a = STLD(x, 1, y); break;
    case T_SBF: ST(x, 1); fence(); a = LD(y); break;
    case T_SBAMO: amoswap(x, 1); a = LD(y); break;
    case T_MP: if (h == 0) { ST(x, 1); ST(y, 1); } else { a = LD(y); b = LD(x); } break;
    case T_LB: if (h == 0) { a = LD(x); ST(y, 1); } else { a = LD(y); ST(x, 1); } break;
    case T_CORR: if (h == 0) ST(x, 1); else { a = LD(x); b = LD(x); } break;
    case T_2P2W: if (h == 0) { ST(x, 1); ST(y, 2); } else { ST(y, 1); ST(x, 2); } break;
    case T_WRC: if (h == 0) ST(x, 1); else if (h == 1) { a = LD(x); ST(y, a); } else { a = LD(y); b = LD(x); } break;
    case T_IRIW: if (h == 0) ST(x, 1); else if (h == 1) ST(y, 1);
                 else if (h == 2) { a = LD(x); b = LD(y); } else { a = LD(y); b = LD(x); } break;
    }
    r[0].v = a; r[1].v = b;
}
static int relaxed(int t, uint32_t x, uint32_t y) {
#define R(h, k) res[h][k].v
    switch (t) {
    case T_SB: case T_SBF: case T_SBAMO: return !R(0, 0) && !R(1, 0);
    case T_MP: return R(1, 0) && !R(1, 1);
    case T_LB: return R(0, 0) && R(1, 0);
    case T_CORR: return R(1, 0) && !R(1, 1);
    case T_2P2W: return x == 1 && y == 1;
    case T_WRC: return R(1, 0) && R(2, 0) && !R(2, 1);
    case T_IRIW: return R(2, 0) && !R(2, 1) && R(3, 0) && !R(3, 1);
    }
    return 0;
}
int main(int h) {
    int n = NH, bad = 0, nosb = PARAM() & 1;
    uint32_t seed = 0x9E3779B9u * (h + 1);
    for (int t = 0; t < NT; t++) {
        if (harts[t] > n) continue;
        uint32_t cnt = 0;
        for (int i = 0; i < ITER; i++) {
            volatile uint32_t *x = &var[(i & 1) * NV].v, *y = &var[(i & 1) * NV + 1].v;
            if (h == 0) { *x = 0; *y = 0; }
            barrier(n);
            uint32_t k = rnd(&seed);            /* start from a random mix of cached copies */
            if (k & 0x100) (void)*x;
            if (k & 0x200) (void)*y;
            barrier(n);
            for (volatile int d = k >> 4 & 7; d; d--) ;
            if (h < harts[t]) body(t, h, x, y, res[h]);
            barrier(n);
            if (h == 0) cnt += relaxed(t, *x, *y);
            barrier(n);
        }
        if (h == 0) {
            int ok = cnt == 0 || (allowed[t] && !nosb);
            bad |= !ok;
            putstr(name[t]); putstr(" "); putnum(cnt); putstr("/"); putnum(ITER);
            putstr(ok ? cnt ? " allowed\n" : " never\n" : " FORBIDDEN\n");
        }
    }
    return bad;
}
