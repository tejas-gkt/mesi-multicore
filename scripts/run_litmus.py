#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Run the litmus tests on 4 harts for several seeds and add the outcomes up. Writes results/litmus.md."""
import collections, concurrent.futures as cf, os, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
B = ROOT / "build"
elf = B / "litmus4.elf"
subprocess.run(["riscv64-unknown-elf-gcc", "-march=rv32ima_zicsr", "-mabi=ilp32", "-std=gnu11", "-O2", "-DNH=4", "-nostdlib",
                "-nostartfiles", "-Wl,--no-warn-rwx-segments", f"-I{ROOT}/bench", f"-T{ROOT}/tests/link.ld", f"{ROOT}/bench/crt.S",
                f"{ROOT}/bench/lib.c", f"{ROOT}/tests/litmus.c", "-lgcc", "-o", str(elf)], check=True)
CFG = {"tso": ("n4", 0), "sc": ("n4_sb0", 1)}
RUNS = [["lat=20"], ["lat=3"]] + [[f"rand={s}", f"lat={5 * s}"] for s in range(1, 5)]


def run(job):
    c, a = job
    r = subprocess.run([str(B / CFG[c][0] / "sim"), str(elf), f"param={CFG[c][1]}"] + a, capture_output=True, text=True)
    return c, a, r


tot = {c: collections.Counter() for c in CFG}
num = collections.Counter()
bad = 0
with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
    for c, a, r in ex.map(run, [(c, a) for c in CFG for a in RUNS]):
        if r.returncode:
            bad += 1
            print("FAIL", c, a, r.stdout[-500:])
        for n, k, m in re.findall(r"^(\S+) (\d+)/(\d+) ", r.stdout, re.M):
            tot[c][n] += int(k)
            num[c, n] += int(m)
md = ["# Litmus tests", "", "How often the outcome that sequential consistency forbids was seen, on four harts.", "",
      "| Test | Runs | Store buffer (TSO) | No store buffer (SC) | TSO allows it |", "|---|---:|---:|---:|---|"]
for n in tot["tso"]:
    md.append(f"| {n} | {num['tso', n]:,} | {tot['tso'][n]} | {tot['sc'][n]} | {'yes' if n == 'SB' else 'no'} |")
(ROOT / "results/litmus.md").write_text("\n".join(md) + "\n")
print("\n".join(md[4:]))
bad += tot["tso"]["SB"] == 0          # the test must be sharp enough to see the store buffer
print("FAIL litmus" if bad else "PASS litmus")
sys.exit(bool(bad))
