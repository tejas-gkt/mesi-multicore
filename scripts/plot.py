#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Draw the README figure from results/bench.json."""
import json, pathlib
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = pathlib.Path(__file__).resolve().parent.parent
D = json.loads((ROOT / "results/bench.json").read_text())
INK, SOFT, GRID = "#191919", "#666666", "#e6e6e6"
plt.rcParams.update({"font.size": 10, "text.color": INK, "axes.labelcolor": SOFT, "xtick.color": SOFT, "ytick.color": SOFT})


def frame(ax, axis):
    ax.spines[["top", "right", "left", "bottom"]].set_visible(False)
    ax.grid(axis=axis, color=GRID, lw=0.8)
    ax.set_axisbelow(True)
    ax.tick_params(length=0)


names = list(dict.fromkeys(r["bench"] for r in D))
cyc = lambda b, v: next(r["cycles"] for r in D if (r["bench"], r["variant"], r["harts"]) == (b, v, 2))
rows = sorted(((cyc(b, "msi_mem") / cyc(b, "mesi"), b) for b in names))
fig, ax = plt.subplots(figsize=(8, 3.8), dpi=150)
ax.barh([b for _, b in rows], [s for s, _ in rows], 0.6, color="#257de0")
for i, (s, _) in enumerate(rows):
    ax.text(s + 0.08, i, f"{s:.2f}x", va="center", fontsize=9, color=INK)
ax.axvline(1, color=SOFT, lw=1)
frame(ax, "x")
ax.tick_params(axis="y", labelcolor=INK)
ax.set_xlabel("Speed-up of MESI with cache-to-cache transfer over MSI through memory, two harts")
fig.tight_layout()
fig.savefig(ROOT / "results/speedup.png")
