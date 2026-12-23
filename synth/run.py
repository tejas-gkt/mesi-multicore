#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Synthesize (yosys) and place and route (nextpnr) for a Lattice ECP5. Writes results/synth.md."""
import concurrent.futures as cf, pathlib, re, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
B = ROOT / "build"
B.mkdir(exist_ok=True)
SEEDS = (1, 2, 3)
VARIANTS = {"One hart": "-set N 1", "Two harts": "-set N 2"}
DEVICE, FREQ = "--45k", "50"
FILES = "rtl/*.sv synth/synth_top.sv"


def synth(i):
    prm = list(VARIANTS.values())[i]
    subprocess.run(["yosys", "-q", "-p", f"read_verilog -sv {FILES}; " + (f"chparam {prm} synth_top; " if prm else "") +
                    f"synth_ecp5 -abc9 -top synth_top -json build/syn{i}.json; tee -o build/syn{i}.stat stat"], cwd=ROOT, check=True, capture_output=True)
    s = (B / f"syn{i}.stat").read_text()
    return {k: int((re.findall(rf"\b{k}\s+(\d+)", s) or [0])[-1]) for k in ("LUT4", "CCU2C", "TRELLIS_FF", "TRELLIS_DPR16X4", "DP16KD", "MULT18X18D")}


def pnr(j):
    i, seed = j
    r = subprocess.run(["nextpnr-ecp5", DEVICE, "--package", "CABGA381", "--json", f"build/syn{i}.json", "--freq", FREQ, "--seed", str(seed),
                        "--timing-allow-fail"], cwd=ROOT, capture_output=True, text=True, check=True)
    (B / f"pnr{i}_{seed}.log").write_text(r.stderr)
    return float(re.findall(r"Max frequency for clock '[^']*clk[^']*': ([\d.]+) MHz", r.stderr)[-1])


n = len(VARIANTS)
with cf.ThreadPoolExecutor(3) as ex:
    area = list(ex.map(synth, range(n)))
    f = list(ex.map(pnr, [(i, s) for i in range(n) for s in SEEDS]))
md = [f"# ECP5 results", "", f"yosys `synth_ecp5 -abc9`, then nextpnr on an LFE5U-{DEVICE[2:-1]}F (speed grade 6), seeds {', '.join(map(str, SEEDS))}.",
      "Bus pins are registered by `synth/synth_top.sv`, whose flip-flops are included. Post-route timing, no hardware run.", "",
      "| Variant | LUT4 | Carry (CCU2C) | Flip-flops | LUT RAM (DPR16X4) | Block RAM | Multipliers | Fmax per seed (MHz) |", "|---|---:|---:|---:|---:|---:|---:|---:|"]
for i, v in enumerate(VARIANTS):
    a = area[i]
    md.append(f"| {v} | " + " | ".join(f"{a[k]:,}" for k in a) + " | " + ", ".join(f"{x:.1f}" for x in f[i * len(SEEDS):(i + 1) * len(SEEDS)]) + " |")
(ROOT / "results/synth.md").write_text("\n".join(md) + "\n")
print("\n".join(md[5:]))
