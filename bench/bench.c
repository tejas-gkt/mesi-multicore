/* SPDX-License-Identifier: MIT */
/* PARAM = benchmark | active harts << 8. Total work is the same for any number of harts. */
#include "smp.h"
#define N 24
static line_t lock, shared, cnt[4], head, tail, sum[4];
static uint32_t packed[4] __attribute__((aligned(64)));
static uint32_t ring[16] __attribute__((aligned(64)));
static uint32_t vec[4096] __attribute__((aligned(64)));
static int ma[N][N], mb[N][N], mc[N][N];

int main(int h) {
    int p = PARAM(), b = p & 0xFF, n = p >> 8, bad = 0;
    if (h == 0) {
        for (int i = 0; i < 4096; i++) vec[i] = i;
        for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) { ma[i][j] = i + j; mb[i][j] = i == j ? 2 : 0; }
    }
    barrier(NH);
    if (h >= n) { barrier(NH); return 0; }
    barrier_on(&bar2_count, &bar2_sense, n);
    if (h == 0) ROI(1);
    switch (b) {
    case 0: {                                   /* test-and-test-and-set lock around a counter */
        for (int i = 0; i < 1200 / n; i++) {
            while (amoswap(&lock.v, 1)) while (lock.v) ;
            shared.v++;
            fence(); lock.v = 0;
        }
        break; }
    case 1: for (int i = 0; i < 4800 / n; i++) amoadd(&shared.v, 1); break;
    case 2: for (int i = 0; i < 4800 / n; i++) { uint32_t o; do o = shared.v; while (!cas(&shared.v, o, o + 1)); } break;
    case 3: for (int i = 0; i < 9600 / n; i++) ((volatile uint32_t *)packed)[h]++; break;     /* false sharing */
    case 4: for (int i = 0; i < 9600 / n; i++) cnt[h].v++; break;                              /* padded */
    case 5:                                     /* single-producer, single-consumer ring */
        if (h == 0) for (uint32_t i = 0; i < 3000; i++) { while (i - tail.v == 16) ; ring[i & 15] = i; __asm__ volatile("" ::: "memory"); head.v = i + 1; }
        if (h == n - 1) for (uint32_t i = 0; i < 3000; i++) { while (head.v == i) ; __asm__ volatile("" ::: "memory"); bad |= ring[i & 15] != i; tail.v = i + 1; }
        break;
    case 6: {                                   /* read, modify, write private blocks of a vector */
        int c = 4096 / n;
        for (int r = 0; r < 2; r++) for (int i = h * c; i < (h + 1) * c; i++) vec[i] += 3;
        break; }
    case 7:                                     /* matrix product, rows dealt out in turn */
        for (int i = h; i < N; i += n) for (int j = 0; j < N; j++) {
            int s = 0;
            for (int k = 0; k < N; k++) s += ma[i][k] * mb[k][j];
            mc[i][j] = s;
        }
        break;
    case 8: {                                   /* sum of a shared read-only vector, three passes */
        uint32_t s = 0;
        for (int r = 0; r < 3; r++) for (int i = h * (4096 / n); i < (h + 1) * (4096 / n); i++) s += vec[i];
        sum[h].v = s;
        break; }
    }
    barrier_on(&bar2_count, &bar2_sense, n);
    if (h == 0) {
        ROI(0);
        uint32_t s = 0;
        switch (b) {
        case 0: bad = shared.v != 1200; break;
        case 1: case 2: bad = shared.v != 4800; break;
        case 3: for (int i = 0; i < n; i++) s += packed[i]; bad = s != 9600; break;
        case 4: for (int i = 0; i < n; i++) s += cnt[i].v; bad = s != 9600; break;
        case 6: for (int i = 0; i < 4096; i++) bad |= vec[i] != (uint32_t)i + 6; break;
        case 7: for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) bad |= mc[i][j] != 2 * (i + j); break;
        case 8: for (int i = 0; i < n; i++) s += sum[i].v; bad = s != 3u * 4096 * 4095 / 2; break;
        }
    } else if (bad) DEV(0x10000000) = '!';
    if (bad) shared.v = 0xBAD;
    barrier(NH);
    return bad || shared.v == 0xBAD;
}
