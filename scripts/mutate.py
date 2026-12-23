#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the checkers: plant one protocol bug at a time and require a random program to fail."""
import concurrent.futures as cf, os, pathlib, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MUT = [  # file, original, bug
    ("l1d.sv", "if (sh1) s1[sset] <= s_inv ? I : S;", "if (sh1) s1[sset] <= S;"),
    ("l1d.sv", "if (sh0) s0[sset] <= s_inv ? I : S;", "if (sh0) s0[sset] <= s_inv ? I : sst;"),
    ("l1d.sv", "wire ev_need  = wst == M;", "wire ev_need  = wst == M && !s_pend && !lru[0];"),
    ("l1d.sv", "!need_m ? RD : hit ? UPG : RDX;", "!need_m ? RD : way == vway && !hit ? RDX : UPG;"),
    ("l1d.sv", "(b_shared || MESI == 0) ? S : E;\n            else     s0", "(MESI == 0) ? S : E;\n            else     s0"),
    ("l1d.sv", "if (s_inv && resv && resva[AW-1:LW+2] == s_line) resv <= 0;", ""),
    ("l1d.sv", "tag1[set] <= mtag; stag1[set] <= mtag; end", "tag1[set] <= mtag; end"),
    ("l1d.sv", "wire  s_miss = s_look && !(sh0 || sh1);", "wire  s_miss = s_look && !(sst[1]);"),
    ("coh_bus.sv", "wgo <= dirty && (c == RD || C2C == 0);", "wgo <= dirty && C2C == 0;"),
    ("coh_bus.sv", "|| waddr[AW-1:LW+2] == paddr[AW-1:LW+2]", ""),
    ("coh_bus.sv", "else if (ov && (c != RDX || C2C == 0))", "else if (ov)"),
    ("coh_bus.sv", "assign shared = sh;", "assign shared = sh && !dirty;"),
    ("lsu.sv", "if (mv && mst && ma[31:2] == addr[31:2]) x_hit = 1;", ""),
    ("lsu.sv", "&& (h_be & mbe) == mbe;", ";"),
    ("lsu.sv", "(order ? empty : mld", "(order ? 1'b1 : mld"),
    ("lsu.sv", "(mfen && empty)", "mfen"),
]
# A fence that does not wait only shows up in the litmus tests.
LITMUS = {15}


def run(n):
    f, a, b = MUT[n]
    d = ROOT / "build" / f"mut{n}"
    d.mkdir(parents=True, exist_ok=True)
    rtl = []
    for p in sorted((ROOT / "rtl").glob("*.sv")):
        t = p.read_text()
        if p.name == f:
            if t.count(a) != 1:
                return n, "BAD PATTERN"
            t = t.replace(a, b)
        (d / p.name).write_text(t)
        rtl.append(str(d / p.name))
    size = [] if n in LITMUS else ["-GDC_SETS=2", "-GIC_SETS=16"]
    harts = "4" if n in LITMUS else "2"
    c = subprocess.run(["verilator", "--cc", "--exe", "--build", "-j", "1", "--x-initial", "unique", "--top-module", "rv32_smp", "-Wno-fatal",
                        "-CFLAGS", f"-DNH={harts}", f"-GN={harts}"] + size + ["-Mdir", str(d / "o")] + rtl +
                       [str(ROOT / "tb/sim.cpp"), "-o", "sim"], capture_output=True, text=True)
    if c.returncode:
        return n, "DOES NOT COMPILE " + c.stderr[-300:]
    if n in LITMUS:
        r = subprocess.run([str(d / "o/sim"), str(ROOT / "build/litmus4.elf"), "lat=20", "max=8000000"], capture_output=True, text=True)
        return n, "caught by litmus" if "FORBIDDEN" in r.stdout else "SURVIVED"
    r = subprocess.run([sys.executable, str(ROOT / "scripts/run_random.py"), str(d / "o/sim"), "150", str(1000 + 200 * n), "2", "--fail-fast"],
                       capture_output=True, text=True)
    return n, "caught by random" if r.returncode else "SURVIVED"


with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
    res = list(ex.map(run, range(len(MUT))))
for n, r in res:
    print(f"{r:17s} {MUT[n][0]}: {MUT[n][1][:66]!r} -> {MUT[n][2][:56]!r}")
bad = [n for n, r in res if not r.startswith("caught")]
print(f"{len(MUT) - len(bad)}/{len(MUT)} planted bugs caught")
sys.exit(bool(bad))
