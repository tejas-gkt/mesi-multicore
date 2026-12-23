// SPDX-License-Identifier: MIT
// Memory-order checker. It watches the instant every access takes effect in a cache and checks
//   1. coherence: a read returns the last value written anywhere, byte for byte, and no other
//      hart touches a line in the cycle it is written
//   2. TSO: a hart's stores take effect in program order, exactly once; a load never misses
//      an older store of its own hart; forwards return that hart's newest buffered store
//   3. atomicity: AMOs write op(old, rs2); no other write slips between LR and a successful SC
//   4. the value each instruction retires with is the value it was given in 1 or 2
#pragma once
#include <array>
#include <deque>
#include <string>
#include <unordered_map>
#include "iss.h"

struct Order {
    struct Acc { uint32_t a, d, old; uint8_t be; uint64_t at = 0; };      // at: global order of writes seen so far
    struct Hart { std::deque<Acc> pend, early, loads; uint32_t res = 0; uint64_t res_at = 0; };   // last LR
    Ram &g;                       // globally visible memory
    std::vector<Hart> h;
    uint64_t clock = 0;
    std::unordered_map<uint32_t, std::array<uint64_t, 8>> wrote;                  // per word: last write by each hart
    std::string err;
    uint64_t reads = 0, writes = 0, forwards = 0, atomics = 0;
    Order(Ram &r, int n) : g(r), h(n) {}
    static uint32_t mask(uint8_t be) { uint32_t m = 0; for (int i = 0; i < 4; i++) if (be >> i & 1) m |= 0xFFu << 8 * i; return m; }
    void bad(int i, const char *s, uint32_t a) { char b[160]; snprintf(b, sizeof b, "hart %d: %s at %08x", i, s, a); if (err.empty()) err = b; }

    void retire(int i, const Step &s, uint32_t got) {
        if (!s.mem || !(s.maddr >> 31)) return;
        uint32_t op = s.insn & 0x7F, f3 = s.insn >> 12 & 7, a = s.maddr, w = a & ~3u;
        Hart &q = h[i];
        if (op == 0x03 || (op == 0x2F && s.insn >> 27 == 2)) {
            if (q.loads.empty() || q.loads.front().a != w) return bad(i, "load retired without an access", a);
            uint32_t v = q.loads.front().d >> 8 * (a & 3);
            uint8_t want = ((1u << (1u << (f3 & 3))) - 1) << (a & 3);
            if (want & ~q.loads.front().be) bad(i, "forward does not cover the load", a);
            if (op == 0x2F) { q.res = w; q.res_at = q.loads.front().at; }
            q.loads.pop_front();
            v = f3 == 0 ? (int32_t)(int8_t)v : f3 == 1 ? (int32_t)(int16_t)v : f3 == 4 ? v & 0xFF : f3 == 5 ? v & 0xFFFF : v;
            if (s.rd && v != got) bad(i, "load retired with the wrong value", a);
        } else if (op == 0x23) {
            Acc x{w, s.mdata << 8 * (a & 3), 0, (uint8_t)(((1u << (1u << f3)) - 1) << (a & 3))};
            if (q.early.empty()) { q.pend.push_back(x); return; }
            Acc e = q.early.front(); q.early.pop_front();
            if (e.a != x.a || e.be != x.be || ((e.d ^ x.d) & mask(x.be))) bad(i, "store wrote something else", a);
        } else {
            uint32_t f = s.insn >> 27, b = s.mdata;
            if (f == 3 && s.rd && got) return;                              // failed SC: no access
            if (q.early.empty() || q.early.front().a != w) { if (!(f == 3 && !s.rd)) bad(i, "atomic retired without an access", a); return; }
            Acc e = q.early.front(); q.early.pop_front();
            uint32_t o = e.old, n = 0;
            switch (f) {
            case 0: n = o + b; break;  case 1: case 3: n = b; break; case 4: n = o ^ b; break;
            case 8: n = o | b; break;  case 12: n = o & b; break;
            case 16: n = (int32_t)o < (int32_t)b ? o : b; break; case 20: n = (int32_t)o > (int32_t)b ? o : b; break;
            case 24: n = o < b ? o : b; break; case 28: n = o > b ? o : b; break;
            }
            if (e.d != n) bad(i, "atomic wrote the wrong value", a);
            if (f != 3 && s.rd && got != o) bad(i, "atomic returned the wrong value", a);
            if (f == 3 && (q.res != w || e.at > q.res_at)) bad(i, "SC succeeded after another hart's write", a);
            if (f == 3) q.res = 0;
            atomics++;
        }
    }
    void forward(int i, uint32_t a, uint32_t d) {
        Hart &q = h[i]; a &= ~3u;
        const Acc *m = nullptr;
        for (auto &x : q.pend) if (x.a == a) m = &x;
        if (!m || ((m->d ^ d) & mask(m->be))) bad(i, "forward from the wrong store", a);
        q.loads.push_back({a, d, 0, m ? m->be : uint8_t(0)});
        forwards++;
    }
    struct Ev { bool v, w; uint32_t a, wd, rd; uint8_t be; };
    void perform(const std::vector<Ev> &e) {
        int n = e.size();
        for (int i = 0; i < n; i++) if (e[i].v) {
            for (int j = 0; j < n; j++)
                if (j != i && e[j].v && e[i].w && (e[i].a ^ e[j].a) >> 5 == 0) bad(i, "write while another hart uses the line", e[i].a);
            if (e[i].rd != g.r32(e[i].a) && (!e[i].w || h[i].pend.empty())) bad(i, "stale data read", e[i].a);
            if (!e[i].w) {
                for (auto &x : h[i].pend) if (x.a == e[i].a && (x.be & e[i].be)) bad(i, "load overtook an older store to the same bytes", e[i].a);
                h[i].loads.push_back({e[i].a, e[i].rd, 0, 15, clock});
                reads++;
            }
        }
        for (int i = 0; i < n; i++) if (e[i].v && e[i].w) {
            Hart &q = h[i];
            if (q.pend.empty()) {
                uint64_t other = 0;
                for (int j = 0; j < n; j++) if (j != i) other = std::max(other, wrote[e[i].a][j]);
                q.early.push_back({e[i].a, e[i].wd, g.r32(e[i].a), e[i].be, other});
            }
            else {
                Acc x = q.pend.front(); q.pend.pop_front();
                if (x.a != e[i].a || x.be != e[i].be || ((x.d ^ e[i].wd) & mask(x.be))) bad(i, "store out of order or altered", e[i].a);
            }
            g.w(e[i].a, e[i].wd, e[i].be);
            wrote[e[i].a][i] = ++clock;
            writes++;
        }
    }
};
