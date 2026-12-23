#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Run random multi-hart programs under the memory-order checker.
usage: run_random.py [sim] [programs] [first seed] [harts] [--fail-fast]"""
import concurrent.futures as cf, os, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SIM = sys.argv[1] if len(sys.argv) > 1 else str(ROOT / "build/n2/sim")
N = int(sys.argv[2]) if len(sys.argv) > 2 else 200
FIRST = int(sys.argv[3]) if len(sys.argv) > 3 else 1
pos = [x for x in sys.argv[1:] if x[0] != "-"]
H = pos[3] if len(pos) > 3 else "2"
FAST = "--fail-fast" in sys.argv
OUT = pathlib.Path(SIM).resolve().parent / "rand"
OUT.mkdir(parents=True, exist_ok=True)


stop = False


def one(seed):
    global stop
    if stop:
        return seed, "", [0] * 7
    elf, asm = OUT / f"r{seed}", OUT / f"r{seed}.S"
    asm.write_text(subprocess.run([sys.executable, str(ROOT / "scripts/randprog.py"), str(seed), "--harts", H],
                                  capture_output=True, text=True, check=True).stdout)
    subprocess.run(["riscv64-unknown-elf-gcc", "-march=rv32ima_zicsr_zifencei", "-mabi=ilp32", "-nostdlib", "-static", "-Wl,--no-warn-rwx-segments",
                    f"-T{ROOT}/tests/link.ld", str(asm), "-o", str(elf)], check=True)
    r = subprocess.run([SIM, str(elf), f"lat={seed % 23}", "max=3000000"] + [f"rand={seed}"] * (seed % 4 > 0),
                       capture_output=True, text=True)
    m = re.search(r"instret=(\d+).*c2c=(\d+).*reads=(\d+) writes=(\d+) forwards=(\d+) atomics=(\d+) irqs=(\d+)", r.stdout)
    if r.returncode == 0 and m:
        asm.unlink(); elf.unlink()
        return seed, "", [int(x) for x in m.groups()]
    stop = FAST
    return seed, (r.stdout + r.stderr)[-700:], [0] * 7


with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
    res = list(ex.map(one, range(FIRST, FIRST + N)))
bad = [(s, m) for s, m, _ in res if m]
for s, m in bad[:5]:
    print(f"FAIL seed {s}\n{m}")
t = [sum(x[i] for _, _, x in res) for i in range(7)]
print(f"{'FAIL' if bad else 'PASS'} random, {H} harts: {N - len(bad)}/{N} programs, {t[0]:,} instructions, {t[2]:,} reads, {t[3]:,} writes, "
      f"{t[4]:,} forwards, {t[5]:,} atomics, {t[1]:,} cache-to-cache transfers, {t[6]:,} interrupts")
sys.exit(bool(bad))
