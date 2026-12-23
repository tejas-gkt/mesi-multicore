// SPDX-License-Identifier: MIT
// Testbench for the multicore: AXI memory and devices, one reference model per hart for
// everything except memory values, and the memory-order checker for those.
#include <cinttypes>
#include <random>
#include "Vrv32_smp.h"
#include "elf.h"
#include "order.h"
#include "verilated.h"

#ifndef NH
#define NH 2
#endif
static uint64_t arg(int c, char **v, const char *k, uint64_t d) {
    size_t n = strlen(k);
    for (int i = 1; i < c; i++) if (!strncmp(v[i], k, n) && v[i][n] == '=') return strtoull(v[i] + n + 1, 0, 0);
    return d;
}
template <class T> static uint32_t lane(const T &x, int i) {
    if constexpr (std::is_integral_v<T>) return (uint64_t)x >> 32 * i; else return x[i];
}

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: sim prog.elf [lat=N] [rand=SEED] [max=N] [quiet=1] [param=N]\n"); return 2; }
    const uint64_t lat = arg(argc, argv, "lat", 20), seed = arg(argc, argv, "rand", 0), max = arg(argc, argv, "max", 50000000);
    const uint32_t param = arg(argc, argv, "param", 0);
    const bool rnd = seed != 0, quiet = arg(argc, argv, "quiet", 0);
    std::mt19937 rng(seed ? seed : 1);
    auto coin = [&](int pct) { return !rnd || (int)(rng() % 100) < pct; };

    Ram ram(16 << 20);
    uint32_t tohost = load_elf(argv[1], ram, "tohost");
    Ram gold = ram;
    Order ord(gold, NH);
    std::vector<Iss> iss;
    for (int i = 0; i < NH; i++) { iss.emplace_back(gold); iss[i].hart = i; }
    if (rnd) { Verilated::randReset(2); Verilated::randSeed(seed); }
    auto *t = new Vrv32_smp;

    struct { bool on = false; uint32_t addr = 0; int left = 0; uint64_t when = 0; uint32_t d[8] = {}; } rd;    // data as of the address phase
    struct { bool aw = false, w = false, b = false; uint32_t addr = 0; uint64_t bwhen = 0; } wr;
    std::deque<std::pair<uint32_t, uint8_t>> wd;
    uint64_t mtime = 0, cmp[NH];
    for (auto &x : cmp) x = ~0ull;
    uint32_t msip = 0;
    auto dev_rd = [&](uint32_t a) -> uint32_t {
        if (a >= 0x02000000 && a < 0x02000000 + 4 * NH) return msip >> (a - 0x02000000) / 4 & 1;
        if (a >= 0x02004000 && a < 0x02004000 + 8 * NH) return cmp[(a - 0x02004000) / 8] >> (a & 4 ? 32 : 0);
        if (a == 0x0200BFF8) return mtime;
        if (a == 0x0200BFFC) return mtime >> 32;
        if (a == 0x10000008) return param;
        if (a == 0x1000000C) return rng();
        return 0;
    };
    // counters: cycles, retired, bus transactions, upgrades, invalidating, cache-to-cache, memory reads, full, line writes
    enum { CYC, INS, BUS, UPGR, INV, C2C, MEMR, FULL, MEMW, NC };
    uint64_t c[NC] = {}, c0[NC] = {}, roi[NC] = {};
    bool in_roi = false;
    auto dev_wr = [&](uint32_t a, uint32_t v) {
        if (a >= 0x02000000 && a < 0x02000000 + 4 * NH) { int k = (a - 0x02000000) / 4; msip = (msip & ~(1u << k)) | (v & 1) << k; }
        if (a >= 0x02004000 && a < 0x02004000 + 8 * NH) {
            uint64_t &x = cmp[(a - 0x02004000) / 8];
            x = a & 4 ? (x & 0xFFFFFFFFull) | (uint64_t)v << 32 : (x & ~0xFFFFFFFFull) | v;
        }
        if (a == 0x10000000 && !quiet) putchar(v & 0xFF);
        if (a == 0x10000004) {
            if (v) { memcpy(c0, c, sizeof c); in_roi = true; }
            else if (in_roi) { in_roi = false; for (int i = 0; i < NC; i++) roi[i] += c[i] - c0[i]; }
        }
    };
    auto fail = [&](const std::string &why) {
        printf("FAIL %s: %s at cycle %" PRIu64 "\n", argv[1], why.c_str(), c[CYC]);
        exit(1);
    };

    uint64_t last_ret[NH] = {}, irqs = 0;
    int code = -1;
    t->rst = 1; t->arready = t->rvalid = t->awready = t->wready = t->bvalid = 0;
    for (uint64_t cyc = 0; cyc < max && code < 0; cyc++) {
        if (cyc == 5) t->rst = 0;
        bool rgo = rd.on && rd.when <= cyc && coin(70);
        t->rvalid = rgo;
        t->rdata = rgo ? (rd.addr >> 31 ? rd.d[8 - rd.left] : dev_rd(rd.addr)) : 0xDEADBEEF;
        t->rlast = rgo && rd.left == 1;
        t->arready = !rd.on && coin(70);
        t->awready = !wr.aw && coin(70);
        t->wready = coin(70);
        t->bvalid = wr.b && wr.bwhen <= cyc;
        uint32_t tm = 0;
        for (int i = 0; i < NH; i++) tm |= (mtime >= cmp[i]) << i;
        t->irq_timer = tm; t->irq_soft = msip; t->irq_ext = 0;
        t->clk = 0; t->eval();

        if (!t->rst) {
            c[CYC]++;
            for (int i = 0; i < NH; i++) {
                bool v = t->t_valid >> i & 1, tr = t->t_trap >> i & 1;
                if (!v && !tr) { if (cyc - last_ret[i] > 50000) fail("hart " + std::to_string(i) + " made no progress for 50000 cycles"); continue; }
                last_ret[i] = cyc;
                uint32_t pc = lane(t->t_pc, i), insn = lane(t->t_insn, i), got = lane(t->t_wdata, i), cause = lane(t->t_cause, i);
                uint8_t rdn = t->t_rd >> 5 * i & 31;
                if (tr && cause >> 31) {
                    irqs++;
                    if (iss[i].pc != pc || !iss[i].interrupt(cause)) fail("bad interrupt");
                    continue;
                }
                Step s = iss[i].step(got, true);
                bool bad = s.pc != pc || s.insn != insn || s.trap != tr;
                if (s.trap) bad |= s.cause != cause;
                else bad |= s.rd != rdn || (s.rd && s.wdata != got) || (s.mem && s.maddr != lane(t->t_maddr, i)) ||
                            (s.store && s.mdata != lane(t->t_mdata, i));
                if (bad) {
                    printf("hart %d model pc=%08x insn=%08x x%d=%08x trap=%d\n", i, s.pc, s.insn, s.rd, s.wdata, s.trap);
                    printf("hart %d rtl   pc=%08x insn=%08x x%d=%08x trap=%d\n", i, pc, insn, rdn, got, tr);
                    fail("retirement differs from the model");
                }
                if (v) {
                    c[INS]++;
                    ord.retire(i, s, got);
                    if (s.store && s.maddr == tohost && s.mdata) code = s.mdata;
                }
            }
            for (int i = 0; i < NH; i++) if (t->f_valid >> i & 1) ord.forward(i, lane(t->f_addr, i), lane(t->f_data, i));
            std::vector<Order::Ev> ev(NH);
            for (int i = 0; i < NH; i++)
                ev[i] = {bool(t->p_valid >> i & 1), bool(t->p_write >> i & 1), lane(t->p_addr, i), lane(t->p_wdata, i),
                         lane(t->p_rdata, i), uint8_t(t->p_be >> 4 * i & 15)};
            ord.perform(ev);
            if (!ord.err.empty()) fail(ord.err);
            c[BUS] += t->ev_bus & 1; c[UPGR] += t->ev_bus >> 1 & 1; c[INV] += t->ev_bus >> 2 & 1;
            c[C2C] += t->ev_bus >> 3 & 1; c[MEMR] += t->ev_bus >> 4 & 1; c[FULL] += __builtin_popcount(t->ev_full);
        }
        bool ar = t->arvalid && t->arready, r = t->rvalid && t->rready, aw = t->awvalid && t->awready,
             w = t->wvalid && t->wready, b = t->bvalid && t->bready, wl = t->wlast;
        if (t->rst) ar = r = aw = w = b = false;
        uint32_t ara = t->araddr, awa = t->awaddr, wdt = t->wdata; int arl = t->arlen; uint8_t strb = t->wstrb;
        if (aw && t->awlen) c[MEMW]++;
        t->clk = 1; t->eval();
        if (r) { rd.addr += 4; if (--rd.left == 0) rd.on = false; }
        if (ar) {
            rd.on = true; rd.addr = ara; rd.left = arl + 1; rd.when = cyc + lat + (rnd ? rng() % 20 : 0);
            for (int k = 0; k < rd.left; k++) rd.d[8 - rd.left + k] = ram.r32(ara + 4 * k);
        }
        if (aw) { wr.aw = true; wr.addr = awa; }
        if (w) { wd.push_back({wdt, strb}); if (wl) wr.w = true; }
        if (wr.aw && wr.w && !wr.b) {
            for (auto &d : wd) {
                if (wr.addr >> 31) ram.w(wr.addr, d.first, d.second); else dev_wr(wr.addr, d.first);
                wr.addr += 4;
            }
            wd.clear(); wr.b = true; wr.bwhen = cyc + (rnd ? 1 + rng() % 20 : lat);
        }
        if (b) wr.aw = wr.w = wr.b = false;
        mtime++;
    }
    if (code < 0) fail("cycle limit");
    if (!roi[CYC]) memcpy(roi, c, sizeof c);
    printf("%s %s code=%d cycles=%" PRIu64 " instret=%" PRIu64 " bus=%" PRIu64 " upgrades=%" PRIu64 " invalidating=%" PRIu64
           " c2c=%" PRIu64 " memreads=%" PRIu64 " memwrites=%" PRIu64 " sbfull=%" PRIu64 " | checked reads=%" PRIu64 " writes=%" PRIu64
           " forwards=%" PRIu64 " atomics=%" PRIu64 " irqs=%" PRIu64 "\n",
           code == 1 ? "PASS" : "FAIL", argv[1], code, roi[CYC], roi[INS], roi[BUS], roi[UPGR], roi[INV], roi[C2C], roi[MEMR],
           roi[MEMW], roi[FULL], ord.reads, ord.writes, ord.forwards, ord.atomics, irqs);
    return code != 1;
}
