/* SPDX-License-Identifier: MIT */
#pragma once
#include <stdint.h>
#define DEV(a) (*(volatile uint32_t *)(a))
#define ROI(on) (DEV(0x10000004) = (on))
#define PARAM() DEV(0x10000008)
#define fence() __asm__ volatile("fence" ::: "memory")
typedef struct { volatile uint32_t v; uint32_t pad[15]; } __attribute__((aligned(64))) line_t;

static inline uint32_t amoadd(volatile uint32_t *p, uint32_t v) {
    uint32_t r; __asm__ volatile("amoadd.w %0, %2, %1" : "=r"(r), "+A"(*p) : "r"(v) : "memory"); return r;
}
static inline uint32_t amoswap(volatile uint32_t *p, uint32_t v) {
    uint32_t r; __asm__ volatile("amoswap.w %0, %2, %1" : "=r"(r), "+A"(*p) : "r"(v) : "memory"); return r;
}
static inline int cas(volatile uint32_t *p, uint32_t was, uint32_t now) {   /* returns 1 on success */
    uint32_t r, f;
    __asm__ volatile("1: lr.w %0, %2\n bne %0, %3, 2f\n sc.w %1, %4, %2\n bnez %1, 1b\n2:"
                     : "=&r"(r), "=&r"(f), "+A"(*p) : "r"(was), "r"(now) : "memory");
    return r == was;
}
extern line_t bar_count, bar_sense, bar2_count, bar2_sense;
#define barrier(n) barrier_on(&bar_count, &bar_sense, n)
static inline void barrier_on(line_t *count, line_t *sense, int n) {
    uint32_t s = sense->v;
    if (amoadd(&count->v, 1) == (uint32_t)n - 1) { count->v = 0; fence(); sense->v = s + 1; fence(); }
    else while (sense->v == s) ;
    fence();
}
static inline uint32_t rnd(uint32_t *s) { uint32_t x = *s; x ^= x << 13; x ^= x >> 17; x ^= x << 5; return *s = x; }
void putstr(const char *s);
void putnum(uint32_t v);
