// SPDX-License-Identifier: MIT
// Reference model: RV32IMA + Zicsr, machine mode only. Written from the ISA manual,
// independently of the RTL; the testbench runs it in lock step with the pipeline.
#pragma once
#include <cstdint>
#include <cstring>
#include <vector>

struct Ram {
    static constexpr uint32_t BASE = 0x80000000u;
    std::vector<uint8_t> b;
    explicit Ram(size_t n) : b(n, 0) {}
    bool has(uint32_t a) const { return a >= BASE && a - BASE < b.size(); }
    uint32_t r32(uint32_t a) const { uint32_t v = 0; a = (a & ~3u) - BASE; if (a + 4 <= b.size()) memcpy(&v, &b[a], 4); return v; }
    void w(uint32_t a, uint32_t v, uint8_t be) {
        a = (a & ~3u) - BASE;
        if (a + 4 > b.size()) return;
        for (int i = 0; i < 4; i++) if (be >> i & 1) b[a + i] = v >> (8 * i);
    }
};

struct Step {                       // what one instruction did
    uint32_t pc = 0, insn = 0, wdata = 0, cause = 0, maddr = 0, mdata = 0, tval = 0;
    uint8_t rd = 0;
    bool trap = false, mem = false, store = false, unknown = false;   // unknown: value comes from outside
};

struct Iss {
    Ram &m;
    uint32_t x[32] = {}, pc = Ram::BASE, hart = 0;
    uint32_t mie_ = 0, mtvec = 0, mepc = 0, mcause = 0, mtval = 0, mscratch = 0;
    bool ie = false, pie = false, resv = false;
    uint32_t resva = 0;
    uint64_t instret = 0;
    explicit Iss(Ram &r) : m(r) {}

    void enter(uint32_t cause, uint32_t epc, uint32_t tval) {
        pie = ie; ie = false; mepc = epc; mcause = cause; mtval = tval;
        pc = (mtvec & ~3u) + ((mtvec & 1) && cause >> 31 ? 4 * (cause & 15) : 0);
    }
    // Returns false if this interrupt could not have been taken.
    bool interrupt(uint32_t cause) {
        bool ok = ie && (mie_ >> (cause & 31) & 1);
        enter(cause, pc, 0);
        return ok;
    }
    // external: value to use for device loads and counters
    bool csr(uint32_t a, uint32_t &v, bool &ext) {
        ext = false;
        switch (a) {
        case 0x300: v = 0x1800 | pie << 7 | ie << 3; return true;
        case 0x301: v = 0x40001101; return true;
        case 0x304: v = mie_; return true;
        case 0x305: v = mtvec; return true;
        case 0x306: case 0x310: case 0x320: v = 0; return true;
        case 0x340: v = mscratch; return true;
        case 0x341: v = mepc; return true;
        case 0x342: v = mcause; return true;
        case 0x343: v = mtval; return true;
        case 0x344: ext = true; return true;
        case 0xB02: case 0xC02: v = instret; return true;
        case 0xB82: case 0xC82: v = instret >> 32; return true;
        case 0xF14: v = hart; return true;
        case 0xF11: case 0xF12: case 0xF13: case 0xF15: v = 0; return true;
        }
        if (a == 0xB00 || a == 0xB80 || a == 0xC00 || a == 0xC80) { ext = true; return true; }
        uint32_t lo = a & 0x1F, hi = a & ~0x1Fu;
        if ((hi == 0xB00 || hi == 0xC00) && lo >= 3) { if (lo <= 8) ext = true; v = 0; return true; }
        if ((hi == 0xB80 || hi == 0xC80) && lo >= 3) { v = 0; return true; }
        if (hi == 0x320 && lo >= 3) { v = 0; return true; }
        return false;
    }
    void wcsr(uint32_t a, uint32_t v) {
        switch (a) {
        case 0x300: ie = v >> 3 & 1; pie = v >> 7 & 1; break;
        case 0x304: mie_ = v & 0x888; break;
        case 0x305: mtvec = v & ~2u; break;
        case 0x340: mscratch = v; break;
        case 0x341: mepc = v & ~3u; break;
        case 0x342: mcause = v; break;
        case 0x343: mtval = v; break;
        case 0xB02: instret = (instret & ~0xFFFFFFFFull) | v; break;
        case 0xB82: instret = (instret & 0xFFFFFFFFull) | (uint64_t)v << 32; break;
        }
    }

    // `ext` is the DUT's result, used only when the model cannot know the value.
    // `ext_mem` makes every load, LR, SC and AMO result external (multi-hart runs).
    Step step(uint32_t ext, bool ext_mem = false) {
        Step s;
        uint32_t i = m.r32(pc), op = i & 0x7F, f3 = i >> 12 & 7, f7 = i >> 25;
        uint32_t rd = i >> 7 & 31, r1 = i >> 15 & 31, r2 = i >> 20 & 31;
        uint32_t a = x[r1], b = x[r2], npc = pc + 4, v = 0;
        int32_t ii = (int32_t)i >> 20;
        bool we = false, bad = false, counted = true;
        s.pc = pc; s.insn = i;
        auto trap = [&](uint32_t c, uint32_t t) { s.trap = true; s.cause = c; s.tval = t; };
        auto jump = [&](uint32_t t) { if (t & 3) trap(0, t); else npc = t; };
        switch (op) {
        case 0x37: v = i & 0xFFFFF000; we = true; break;
        case 0x17: v = pc + (i & 0xFFFFF000); we = true; break;
        case 0x6F: {
            uint32_t o = (i >> 21 & 0x3FF) << 1 | (i >> 20 & 1) << 11 | (i >> 12 & 0xFF) << 12 | ((int32_t)i >> 31) << 20;
            v = npc; we = true; jump(pc + o); break; }
        case 0x67: if (f3) bad = true; else { v = npc; we = true; jump((a + ii) & ~1u); } break;
        case 0x63: {
            uint32_t o = (i >> 8 & 15) << 1 | (i >> 25 & 63) << 5 | (i >> 7 & 1) << 11 | ((int32_t)i >> 31) << 12;
            bool t = false;
            switch (f3) {
            case 0: t = a == b; break;
            case 1: t = a != b; break;
            case 4: t = (int32_t)a < (int32_t)b; break;
            case 5: t = (int32_t)a >= (int32_t)b; break;
            case 6: t = a < b; break;
            case 7: t = a >= b; break;
            default: bad = true;
            }
            if (t) jump(pc + o);
            break; }
        case 0x03: {
            if (f3 == 3 || f3 > 5) { bad = true; break; }
            uint32_t ea = a + ii, n = 1u << (f3 & 3);
            if (ea & (n - 1)) { trap(4, ea); break; }
            s.mem = true; s.maddr = ea; we = true;
            if (ext_mem || !(ea >> 31)) { v = ext; s.unknown = true; break; }
            v = m.r32(ea) >> 8 * (ea & 3);
            if (f3 == 0) v = (int32_t)(int8_t)v;
            if (f3 == 1) v = (int32_t)(int16_t)v;
            if (f3 == 4) v &= 0xFF;
            if (f3 == 5) v &= 0xFFFF;
            break; }
        case 0x23: {
            if (f3 > 2) { bad = true; break; }
            uint32_t ea = a + (((int32_t)i >> 25) << 5 | rd), n = 1u << f3;
            if (ea & (n - 1)) { trap(6, ea); break; }
            s.mem = s.store = true; s.maddr = ea; s.mdata = b;
            if (ea >> 31 && !ext_mem) m.w(ea, b << 8 * (ea & 3), ((1u << n) - 1) << (ea & 3));
            break; }
        case 0x13: case 0x33: {
            bool imm = op == 0x13;
            uint32_t y = imm ? (uint32_t)ii : b, sh = y & 31;
            if (!imm && f7 == 1) {
                int64_t sa = (int32_t)a, sb = (int32_t)b;
                switch (f3) {
                case 0: v = a * b; break;
                case 1: v = (sa * sb) >> 32; break;
                case 2: v = (sa * (int64_t)(uint64_t)b) >> 32; break;
                case 3: v = ((uint64_t)a * b) >> 32; break;
                case 4: v = b == 0 ? ~0u : (a == 0x80000000u && b == ~0u) ? a : (uint32_t)((int32_t)a / (int32_t)b); break;
                case 5: v = b == 0 ? ~0u : a / b; break;
                case 6: v = b == 0 ? a : (a == 0x80000000u && b == ~0u) ? 0 : (uint32_t)((int32_t)a % (int32_t)b); break;
                case 7: v = b == 0 ? a : a % b; break;
                }
                we = true; break;
            }
            bool alt = f7 == 0x20;
            if (imm ? ((f3 == 1 && f7) || (f3 == 5 && f7 && !alt)) : (f7 && !(alt && (f3 == 0 || f3 == 5)))) { bad = true; break; }
            switch (f3) {
            case 0: v = (!imm && alt) ? a - y : a + y; break;
            case 1: v = a << sh; break;
            case 2: v = (int32_t)a < (int32_t)y; break;
            case 3: v = a < y; break;
            case 4: v = a ^ y; break;
            case 5: v = alt ? (uint32_t)((int32_t)a >> sh) : a >> sh; break;
            case 6: v = a | y; break;
            case 7: v = a & y; break;
            }
            we = true; break; }
        case 0x2F: {
            uint32_t f = i >> 27;
            bool lr = f == 2, sc = f == 3;
            if (f3 != 2 || (lr && r2) || !(f <= 4 || f == 8 || f == 12 || f == 16 || f == 20 || f == 24 || f == 28)) { bad = true; break; }
            if (a & 3) { trap(lr ? 4 : 6, a); break; }
            if (!(a >> 31)) { trap(lr ? 5 : 7, a); break; }
            s.mem = true; s.store = !lr; s.maddr = a; s.mdata = b; we = true;
            if (ext_mem) { v = ext; s.unknown = true; break; }
            uint32_t o = m.r32(a), n = 0;
            if (lr) { v = o; resv = true; resva = a; break; }
            if (sc) { bool ok = resv && resva == a; if (ok) m.w(a, b, 15); v = !ok; resv = false; break; }
            switch (f) {
            case 0: n = o + b; break;
            case 1: n = b; break;
            case 4: n = o ^ b; break;
            case 8: n = o | b; break;
            case 12: n = o & b; break;
            case 16: n = (int32_t)o < (int32_t)b ? o : b; break;
            case 20: n = (int32_t)o > (int32_t)b ? o : b; break;
            case 24: n = o < b ? o : b; break;
            case 28: n = o > b ? o : b; break;
            }
            m.w(a, n, 15); v = o; break; }
        case 0x0F: if (f3 > 1) bad = true; break;
        case 0x73:
            if (f3 == 0) {
                if (i == 0x73) trap(11, 0);
                else if (i == 0x100073) trap(3, pc);
                else if (i == 0x30200073) { npc = mepc; ie = pie; pie = true; }
                else if (i != 0x10500073) bad = true;
            } else if (f3 == 4) bad = true;
            else {
                uint32_t c = i >> 20, old = 0, src = f3 & 4 ? r1 : a;
                bool wr = (f3 & 3) == 1 || r1, e;
                if (!csr(c, old, e) || (wr && (c >> 10) == 3)) { bad = true; break; }
                if (e) { old = ext; s.unknown = true; }
                if (wr) {
                    wcsr(c, (f3 & 3) == 1 ? src : (f3 & 3) == 2 ? old | src : old & ~src);
                    if (c == 0xB02) counted = false;
                    if (c == 0xB82) counted = false;
                }
                v = old; we = true;
            }
            break;
        default: bad = true;
        }
        if (bad) trap(2, i);
        if (s.trap) { s.mem = false; enter(s.cause, pc, s.tval); return s; }
        if (we && rd) { x[rd] = v; s.rd = rd; s.wdata = v; }
        if (counted) instret++;
        pc = npc;
        return s;
    }
};
