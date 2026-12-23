/* SPDX-License-Identifier: MIT */
#include "smp.h"
line_t bar_count, bar_sense, bar2_count, bar2_sense;
void putstr(const char *s) { while (*s) DEV(0x10000000) = *s++; }
void putnum(uint32_t v) {
    char b[11]; int i = 0;
    do b[i++] = '0' + v % 10; while (v /= 10);
    while (i) DEV(0x10000000) = b[--i];
}
void *memset(void *d, int c, unsigned n) { char *a = d; while (n--) *a++ = c; return d; }
