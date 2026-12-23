# Multi-core RISC-V with MESI cache coherence

Two to four RV32IMA cores, each with private caches, that share memory and always
agree on its contents. The caches follow the MESI protocol over a snooping bus and
hand lines directly to each other. Written in SystemVerilog, with a memory-order
checker on every simulated access and a formal proof of the protocol rules.

![Speed-up of MESI with cache-to-cache transfer](results/speedup.png)

## Why

Give each core its own cache and the same address can hold different values in
different places. Coherence hardware prevents that. It is also where a bug is
hardest to see: the wrong value appears once in a million accesses, long after the
cause. So the design keeps every coherence decision in one place, and the
testbench checks every access at the instant it takes effect.

## How it works

```
 hart 0                    hart 1
 pipeline + I$             pipeline + I$
 store buffer (4)          store buffer (4)
 L1 D$ (MESI)              L1 D$ (MESI)
     |   ^ snoop               |   ^ snoop
     v   |                     v   |
 ===== coherence bus: one line transaction at a time =====
                      |
                  AXI4 memory port
```

A line in a cache is in one of four states.

| State | Other copies? | Newer than memory? | A store may write it |
|---|---|---|---|
| Modified | none | yes | at once |
| Exclusive | none | no | at once, and it becomes Modified |
| Shared | maybe | no | after the other copies are removed |
| Invalid | - | - | after the line is fetched |

* **Cache-to-cache transfer:** when another core holds the line as Modified or
  Exclusive, it sends the line directly instead of going through memory.
* **Late decision:** a waiting cache works out its request again every cycle until the
  bus grants it. If its shared copy is taken away while it waits, an upgrade simply
  becomes a full read. This removes the usual race.
* **Memory model:** each core has a store buffer and follows total store order (TSO).
  `fence`, atomics and device accesses wait until the buffer is empty.
* **Instruction caches** read through the same bus, so they can never load old code.

The core is the one from my `rv32-pipelined-core` project, with a small change for
`fence`. See [docs/design.md](docs/design.md).

## Results

Two cores, memory answers 20 cycles after the address. The baseline is the simpler
MSI protocol where shared data always goes through memory.

| Program | Baseline (cycles) | MESI + cache-to-cache | Speed-up |
|---|---:|---:|---:|
| False sharing | 344,539 | 39,216 | **8.79x** |
| Atomic counter (AMO) | 342,759 | 76,910 | **4.46x** |
| Spin lock | 144,854 | 41,518 | **3.49x** |
| Ring buffer | 720,417 | 385,832 | **1.87x** |
| Atomic counter (LR/SC) | 228,039 | 170,611 | **1.34x** |
| Matrix product | 76,346 | 72,212 | 1.06x |
| Padded counters | 34,481 | 34,395 | 1.00x |
| Shared read-only sum | 60,349 | 60,243 | 1.00x |
| Private read-modify-write | 77,234 | 80,268 | 0.96x |

What this shows:

* **The gain comes from cache-to-cache transfer, not from the Exclusive state.** With
  transfers switched on, MSI and MESI are within 0.4% of each other on every program
  except the private one.
* **The Exclusive state always saves traffic, and usually time.** On private data it
  cuts bus transactions by 34% (2,976 to 1,952). At the memory latency used here the
  program still came out 4% slower. At the five other latencies tried, from 5 to 80
  cycles, it was 2% to 24% faster. Two cores compete for one memory port, so small
  shifts in timing move single results by several percent.
* **The store buffer matters most for false sharing:** 7.82x faster than without it.

From one core to four, with the same total work:

| Program | 2 cores | 4 cores |
|---|---:|---:|
| Private read-modify-write | 1.61x | 3.91x |
| Padded counters | 1.97x | 3.75x |
| Shared read-only sum | 1.77x | 3.28x |
| Matrix product | 1.92x | 3.15x |
| Atomic counter (AMO) | 0.44x | 0.50x |
| Atomic counter (LR/SC) | 0.43x | 0.27x |
| Spin lock | 0.51x | 0.19x |

**One contended lock or counter gets slower with more cores.** The line has to travel
between caches for every update. Coherence makes sharing correct, not free.

All tables: [results/bench.md](results/bench.md).

### Cost

yosys and nextpnr on a Lattice ECP5 (LFE5U-45F, speed grade 6), three seeds.
Post-route timing; it has not run on a board.

| Variant | LUT4 | Flip-flops | Block RAM | Multipliers | Fmax per seed (MHz) |
|---|---:|---:|---:|---:|---:|
| One core | 9,044 | 3,077 | 7 | 4 | 36.4, 39.7, 41.7 |
| Two cores | 18,452 | 5,825 | 14 | 8 | 35.0, 34.0, 36.0 |

## Verification

| What | How |
|---|---|
| Protocol rules | proved for all time on the cache and bus RTL: an Exclusive or Modified line has no other copy, only one owner answers, a transaction ends only for the cache that waits for it. Two caches of 2 sets by 2 ways with 2-word lines |
| Data | bounded proof: no stale read within 22 cycles of reset, for any requests and any memory timing. A third check shows that this harness really reaches dirty transfers both ways |
| Every access | a checker follows the global order of writes. It requires that each read returns the latest one, that stores appear in program order, and that atomics are atomic |
| Random programs | 660 multi-core programs that fight over the same lines, on 5 configurations. On the default two-core build: 1,236,997 instructions, 175,774 reads, 77,005 writes, 14,842 atomics |
| Litmus tests | 9 classic memory-model tests, 2,400 runs each on 4 cores, with and without the store buffer |
| The tests themselves | 16 planted bugs, all caught (`make mutate`) |

The litmus results match the TSO model. The store-buffering outcome that TSO allows
was seen 327 times in 2,400 runs. Without the store buffer it was never seen, and
neither was any forbidden outcome ([results/litmus.md](results/litmus.md)).

## Run it

On Ubuntu 24.04:

```sh
sudo apt install verilator make gcc-riscv64-unknown-elf yosys
make -j4 test      # lint, random programs, litmus tests, proofs
make mutate        # planted bugs
make bench         # rewrites results/bench.md
make synth         # needs nextpnr-ecp5
make plots         # needs python3-matplotlib
```

## Layout

```
rtl/l1d.sv        MESI data cache        rtl/coh_bus.sv   coherence bus
rtl/lsu.sv        store buffer           rtl/rv32_smp.sv  top level
rtl/rv32_core.sv, icache, bpred, csr ... the processor core
tb/order.h        memory-order checker   tb/iss.h         instruction-set model
tests/litmus.c    memory-model tests     formal/          proofs
```

## Limits

* The bus handles one line transaction at a time. That is what keeps the protocol
  small, and it limits how many cores make sense. Four is the most tested.
* The caches block: one miss at a time per core.
* The data proof covers 22 cycles from reset, not all time. The checker in simulation
  covers longer runs.
* No second-level cache, no directory, no DMA master on the coherent side.
* Machine mode only, as in the single core.

## License

MIT, see [LICENSE](LICENSE).
