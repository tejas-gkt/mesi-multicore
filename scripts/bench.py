#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Benchmarks: protocol variants on two harts, and scaling to four. Writes results/bench.md and .json."""
import concurrent.futures as cf, json, os, pathlib, re, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
B = ROOT / "build"
B.mkdir(exist_ok=True)
rtl = [str(p) for p in sorted((ROOT / "rtl").glob("*.sv"))]
NAME = ["Spin lock", "Atomic counter (AMO)", "Atomic counter (LR/SC)", "False sharing", "Padded counters", "Ring buffer",
        "Private read-modify-write", "Matrix product", "Shared read-only sum"]
VAR = {"msi_mem": (0, 0, 4), "mesi_mem": (1, 0, 4), "msi": (0, 1, 4), "mesi": (1, 1, 4), "mesi_sc": (1, 1, 0), "msi_sc": (0, 1, 0)}
LATS = [5, 10, 20, 40, 60, 80]
KEYS = ["cycles", "instret", "bus", "upgrades", "invalidating", "c2c", "memreads", "memwrites", "sbfull"]


def build(j):
    n, v = j
    m, c, s = VAR[v]
    subprocess.run(["verilator", "--cc", "--exe", "--build", "-j", "1", "-O3", "--top-module", "rv32_smp", "-Wno-fatal", "-CFLAGS",
                    f"-O2 -DNH={n}", f"-GN={n}", f"-GMESI={m}", f"-GC2C={c}", f"-GSB={s}", "-Mdir", str(B / f"b{n}_{v}")] + rtl +
                   [str(ROOT / "tb/sim.cpp"), "-o", "sim"], check=True, capture_output=True)


def compile_c(n):
    subprocess.run(["riscv64-unknown-elf-gcc", "-march=rv32ima_zicsr", "-mabi=ilp32", "-std=gnu11", "-O2",
                    "-fno-tree-loop-distribute-patterns", f"-DNH={n}", "-nostdlib", "-nostartfiles", "-Wl,--no-warn-rwx-segments",
                    f"-I{ROOT}/bench", f"-T{ROOT}/tests/link.ld", f"{ROOT}/bench/crt.S", f"{ROOT}/bench/lib.c",
                    f"{ROOT}/bench/bench.c", "-lgcc", "-o", str(B / f"bench{n}.elf")], check=True)


def run(j, lat=20):
    n, v, b, a = j
    r = subprocess.run([str(B / f"b{n}_{v}/sim"), str(B / f"bench{n}.elf"), f"param={b + 256 * a}", f"lat={lat}", "max=5000000"],
                       capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"{j}: {r.stdout[-300:]}")
    return j, {k: int(re.search(rf"\b{k}=(\d+)", r.stdout)[1]) for k in KEYS}


builds = [(2, v) for v in VAR] + [(4, "mesi")]
jobs = [(2, v, b, 2) for v in VAR if v != "msi_sc" for b in range(9)] + [(4, "mesi", b, a) for b in range(9) for a in (1, 2, 4) if not (b == 5 and a == 1)]
with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
    list(ex.map(build, builds)); list(ex.map(compile_c, (2, 4)))
    res = dict(ex.map(run, jobs))
    sweep = {(v, t): ex.submit(run, (2, v, 6, 2), t) for v in ("msi", "mesi", "msi_sc", "mesi_sc") for t in LATS}
    sweep = {k: f.result()[1]["cycles"] for k, f in sweep.items()}
md = ["# Benchmark results", "", "Simulated cycles from `make bench`; memory answers 20 cycles after the address. Every run passes the",
      "memory-order checker and checks its own result.", "", "## What each protocol feature buys (two harts)", "",
      "Cycles. The baseline is MSI where sharing goes through memory.", "",
      "| Program | MSI via memory | MESI via memory | MSI + cache-to-cache | MESI + cache-to-cache | Speed-up over baseline |", "|---|---:|---:|---:|---:|---:|"]
for b, nm in enumerate(NAME):
    r = [res[2, v, b, 2]["cycles"] for v in ("msi_mem", "mesi_mem", "msi", "mesi")]
    md.append(f"| {nm} | " + " | ".join(f"{x:,}" for x in r) + f" | {r[0] / r[3]:.2f}x |")
md += ["", "Bus transactions and memory line transfers (reads + writes) in the same runs.", "",
       "| Program | MSI bus | MESI bus | Memory lines, via memory | Memory lines, cache-to-cache |", "|---|---:|---:|---:|---:|"]
for b, nm in enumerate(NAME):
    a, m, w = res[2, "msi", b, 2], res[2, "mesi", b, 2], res[2, "mesi_mem", b, 2]
    md.append(f"| {nm} | {a['bus']:,} | {m['bus']:,} | {w['memreads'] + w['memwrites']:,} | {m['memreads'] + m['memwrites']:,} |")
md += ["", "## Store buffer (two harts, MESI + cache-to-cache)", "", "| Program | No store buffer | 4 entries | Speed-up |", "|---|---:|---:|---:|"]
for b, nm in enumerate(NAME):
    a, m = res[2, "mesi_sc", b, 2]["cycles"], res[2, "mesi", b, 2]["cycles"]
    md.append(f"| {nm} | {a:,} | {m:,} | {a / m:.2f}x |")
md += ["", "## The exclusive state on private data (two harts, cache-to-cache)", "",
       "Private read-modify-write in cycles, against memory latency. The two harts compete for one memory port, so small timing",
       "shifts move single results by several percent.", "",
       "| Memory latency | MSI | MESI | Speed-up | MSI, no store buffer | MESI, no store buffer | Speed-up |", "|---:|---:|---:|---:|---:|---:|---:|"]
for t in LATS:
    a, m, x, y = (sweep[v, t] for v in ("msi", "mesi", "msi_sc", "mesi_sc"))
    md.append(f"| {t} | {a:,} | {m:,} | {a / m:.2f}x | {x:,} | {y:,} | {x / y:.2f}x |")
md += ["", "## Scaling (four-hart build, same total work)", "", "| Program | 1 hart | 2 harts | 4 harts | Speed-up at 4 |", "|---|---:|---:|---:|---:|"]
for b, nm in enumerate(NAME):
    if b == 5: continue
    r = [res[4, "mesi", b, a]["cycles"] for a in (1, 2, 4)]
    md.append(f"| {nm} | " + " | ".join(f"{x:,}" for x in r) + f" | {r[0] / r[2]:.2f}x |")
(ROOT / "results/bench.md").write_text("\n".join(md) + "\n")
(ROOT / "results/bench.json").write_text(json.dumps([{"harts": n, "variant": v, "bench": NAME[b], "active": a, **x} for (n, v, b, a), x in res.items()], indent=0))
print("\n".join(md))
