# Benchmark results

Simulated cycles from `make bench`; memory answers 20 cycles after the address. Every run passes the
memory-order checker and checks its own result.

## What each protocol feature buys (two harts)

Cycles. The baseline is MSI where sharing goes through memory.

| Program | MSI via memory | MESI via memory | MSI + cache-to-cache | MESI + cache-to-cache | Speed-up over baseline |
|---|---:|---:|---:|---:|---:|
| Spin lock | 144,854 | 144,189 | 41,618 | 41,518 | 3.49x |
| Atomic counter (AMO) | 342,759 | 342,759 | 76,910 | 76,910 | 4.46x |
| Atomic counter (LR/SC) | 228,039 | 228,039 | 170,611 | 170,611 | 1.34x |
| False sharing | 344,539 | 344,539 | 39,216 | 39,216 | 8.79x |
| Padded counters | 34,481 | 34,482 | 34,394 | 34,395 | 1.00x |
| Ring buffer | 720,417 | 720,417 | 386,129 | 385,832 | 1.87x |
| Private read-modify-write | 77,234 | 80,414 | 77,119 | 80,268 | 0.96x |
| Matrix product | 76,346 | 76,346 | 72,455 | 72,212 | 1.06x |
| Shared read-only sum | 60,349 | 60,349 | 60,262 | 60,243 | 1.00x |

Bus transactions and memory line transfers (reads + writes) in the same runs.

| Program | MSI bus | MESI bus | Memory lines, via memory | Memory lines, cache-to-cache |
|---|---:|---:|---:|---:|
| Spin lock | 1,228 | 1,223 | 3,590 | 621 |
| Atomic counter (AMO) | 4,778 | 4,778 | 9,518 | 19 |
| Atomic counter (LR/SC) | 4,806 | 4,805 | 4,806 | 2,412 |
| False sharing | 2,417 | 2,416 | 9,568 | 24 |
| Padded counters | 30 | 28 | 29 | 24 |
| Ring buffer | 17,934 | 17,920 | 17,862 | 8,971 |
| Private read-modify-write | 2,976 | 1,952 | 1,952 | 1,948 |
| Matrix product | 343 | 343 | 428 | 327 |
| Shared read-only sum | 1,688 | 1,688 | 1,688 | 1,684 |

## Store buffer (two harts, MESI + cache-to-cache)

| Program | No store buffer | 4 entries | Speed-up |
|---|---:|---:|---:|
| Spin lock | 62,941 | 41,518 | 1.52x |
| Atomic counter (AMO) | 76,908 | 76,910 | 1.00x |
| Atomic counter (LR/SC) | 170,609 | 170,611 | 1.00x |
| False sharing | 306,545 | 39,216 | 7.82x |
| Padded counters | 34,392 | 34,395 | 1.00x |
| Ring buffer | 385,389 | 385,832 | 1.00x |
| Private read-modify-write | 83,626 | 80,268 | 1.04x |
| Matrix product | 72,662 | 72,212 | 1.01x |
| Shared read-only sum | 60,244 | 60,243 | 1.00x |

## The exclusive state on private data (two harts, cache-to-cache)

Private read-modify-write in cycles, against memory latency. The two harts compete for one memory port, so small timing
shifts move single results by several percent.

| Memory latency | MSI | MESI | Speed-up | MSI, no store buffer | MESI, no store buffer | Speed-up |
|---:|---:|---:|---:|---:|---:|---:|
| 5 | 62,930 | 57,322 | 1.10x | 70,255 | 61,403 | 1.14x |
| 10 | 71,082 | 57,424 | 1.24x | 79,561 | 68,086 | 1.17x |
| 20 | 77,119 | 80,268 | 0.96x | 96,076 | 83,626 | 1.15x |
| 40 | 116,002 | 113,255 | 1.02x | 117,535 | 114,958 | 1.02x |
| 60 | 155,029 | 149,056 | 1.04x | 156,465 | 149,529 | 1.05x |
| 80 | 194,009 | 188,036 | 1.03x | 195,445 | 188,508 | 1.04x |

## Scaling (four-hart build, same total work)

| Program | 1 hart | 2 harts | 4 harts | Speed-up at 4 |
|---|---:|---:|---:|---:|
| Spin lock | 21,009 | 41,518 | 110,114 | 0.19x |
| Atomic counter (AMO) | 34,104 | 76,910 | 67,737 | 0.50x |
| Atomic counter (LR/SC) | 72,600 | 170,611 | 264,558 | 0.27x |
| False sharing | 67,792 | 39,216 | 68,199 | 0.99x |
| Padded counters | 67,759 | 34,395 | 18,050 | 3.75x |
| Private read-modify-write | 131,569 | 81,581 | 33,643 | 3.91x |
| Matrix product | 138,717 | 72,217 | 44,033 | 3.15x |
| Shared read-only sum | 106,671 | 60,173 | 32,493 | 3.28x |
