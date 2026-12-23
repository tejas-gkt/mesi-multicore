#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generate a random but always-terminating RV32IMA program for several harts.

Every hart runs different code over the same few cache lines, so lines bounce, upgrades race with
invalidations, victims are snooped while they are being evicted, and LR/SC pairs are interrupted.
Harts also send each other software interrupts and patch their own code with fence.i.
"""
import argparse, random

ap = argparse.ArgumentParser()
ap.add_argument("seed", type=int)
ap.add_argument("--blocks", type=int, default=60)
ap.add_argument("--harts", type=int, default=2)
a = ap.parse_args()
R = random.Random(a.seed)
# x1 link, x2 stack, x3 loop counter, x26/x27 data bases, x28-x31 handler and glue
REG = [f"x{i}" for i in range(4, 26)]
hot = R.sample(REG, 6)
out = []
E = out.append


def r():
    return R.choice(hot) if R.random() < 0.75 else R.choice(REG + ["x0"])


def rd():
    return R.choice(hot) if R.random() < 0.8 else R.choice(REG)


def off(n):
    o = R.choice([0, 4, 8, 28, 32, 36, 60, 64]) if R.random() < 0.8 else R.randrange(0, 160)
    return o - o % n


def addr(n):
    b = R.choice(["x26", "x27"])
    if R.random() < 0.3:                       # another page: same cache set, different tag
        E(f"la {b}, pool"); E(f"li x31, {R.choice([0, 0, 1, 2, 3, 4]) * 2048}"); E(f"add {b}, {b}, x31")
    return f"{off(n)}({b})"


def op():
    k = R.random()
    if k < 0.36:
        E(f"{R.choice('add sub sll slt sltu xor srl sra or and'.split())} {rd()}, {r()}, {r()}")
    elif k < 0.50:
        E(f"{R.choice('addi slti sltiu xori ori andi'.split())} {rd()}, {r()}, {R.randrange(-2048, 2048)}")
    elif k < 0.55:
        E(f"{R.choice('slli srli srai'.split())} {rd()}, {r()}, {R.randrange(32)}")
    elif k < 0.58:
        E(f"{R.choice(['lui', 'auipc'])} {rd()}, {R.randrange(1 << 20)}")
    elif k < 0.66:
        E(f"{R.choice('mul mulh mulhsu mulhu div divu rem remu'.split())} {rd()}, {r()}, {r()}")
    elif k < 0.79:
        o, n = R.choice([("lw", 4), ("lw", 4), ("lh", 2), ("lhu", 2), ("lb", 1), ("lbu", 1)])
        d = rd()
        E(f"{o} {d}, {addr(n)}")
        if R.random() < 0.5:
            E(f"add {rd()}, {d}, {r()}")
    elif k < 0.91:
        o, n = R.choice([("sw", 4), ("sw", 4), ("sh", 2), ("sb", 1)])
        m = addr(n)
        E(f"{o} {r()}, {m}")
        if R.random() < 0.4:
            E(f"{R.choice(['lb', 'lbu'])} {rd()}, {m}")
    elif k < 0.955:
        E(f"addi x30, {R.choice(['x26', 'x27'])}, {off(4)}")
        o = R.choice("amoswap amoadd amoxor amoand amoor amomin amomax amominu amomaxu lrsc sc".split())
        if o == "lrsc":
            E(f"lr.w {rd()}, (x30)")
            k2 = R.random()
            if k2 < 0.1: E("addi x30, x30, 4")
            elif k2 < 0.6: E(f"div x31, {r()}, {r()}")      # leave time for another hart to interfere
            E(f"sc.w {rd()}, {r()}, (x30)")
        elif o == "sc":
            E(f"sc.w {rd()}, {r()}, (x30)")
        else:
            E(f"{o}.w {rd()}, {r()}, (x30)")
    elif k < 0.97:
        E(R.choice([f"csrr {rd()}, minstret", f"csrrw {rd()}, mscratch, {r()}", f"csrrs {rd()}, mscratch, {r()}",
                    f"csrrci {rd()}, mscratch, {R.randrange(32)}", f"csrr {rd()}, mhartid", f"csrr {rd()}, mcycle"]))
    elif k < 0.985:                            # synchronous traps, skipped over by the handler
        E(R.choice(["ecall", "ebreak", ".word 0xffffffff", f"lw {rd()}, 1(x26)", f"sh {r()}, 3(x27)",
                    "csrw mhartid, x0", f"csrr {rd()}, 0x7c0", "amoadd.w x5, x6, (x0)"]))
    elif k < 0.992:                            # software interrupt to any hart
        E(f"li x31, {0x02000000 + 4 * R.randrange(a.harts)}\nli x30, 1\nsw x30, 0(x31)")
    else:
        E("fence")


E(""".section .text.init
.globl _start
_start:
  la x31, handler
  csrw mtvec, x31
  csrr x28, mhartid
  la x2, stack_top
  slli x31, x28, 12
  sub x2, x2, x31""")
for h in range(1, a.harts):
    E(f"li x31, {h}\nbne x28, x31, 1f\nla x31, start{h}\njr x31\n1:")
for h in range(a.harts):
    E(f"start{h}:\nla x26, pool\nla x27, pool + 2048")
    for x in ["x1", "x3", "x29", "x30", "x31"]:
        E(f"li {x}, 0")
    for x in REG:
        E(f"li {x}, {R.choice([0, 1, 0xffffffff, 0x80000000, R.getrandbits(32), R.getrandbits(8)])}")
    E("csrwi mie, 8\ncsrsi mstatus, 8")
    F = 4
    for b in range(a.blocks):
        k = R.random()
        if k < 0.25:
            E(f"li x3, {R.randrange(2, 24)}\n1:")
            for _ in range(R.randrange(1, 6)): op()
            E(f"{R.choice(['beq', 'bne', 'blt', 'bge'])} {r()}, {r()}, 2f")
            for _ in range(R.randrange(1, 4)): op()
            E("2: addi x3, x3, -1\nbnez x3, 1b")
        elif k < 0.40:
            E(f"call f{h}_{R.randrange(F)}")
        elif k < 0.44:
            w = R.randrange(1, 2048) << 20 | int(R.choice(hot)[1:]) << 7 | 0x13
            E(f"la x31, 3f\nli x30, {w}\nsw x30, 0(x31)\nfence.i\n3: nop")
        else:
            E(f"{R.choice(['beq', 'bne', 'bltu', 'bgeu'])} {r()}, {r()}, 4f")
            for _ in range(R.randrange(1, 9)): op()
            E("4:")
    E("j finish")
    for f in range(F):
        E(f"f{h}_{f}: addi x2, x2, -16\nsw x1, 0(x2)")
        for _ in range(R.randrange(1, 6)): op()
        if f < F - 1 and R.random() < 0.8: E(f"call f{h}_{R.randrange(f + 1, F)}")
        E("lw x1, 0(x2)\naddi x2, x2, 16\nret")
E(f"""finish:
  la x31, count
  li x30, 1
  amoadd.w x0, x30, (x31)
5: lw x30, 0(x31)
  li x29, {a.harts}
  bne x30, x29, 5b
  bnez x28, 6f
  li x31, 1
  la x30, tohost
  sw x31, 0(x30)
6: j 6b""")
E(""".align 2
handler:
  sw x29, -4(x2)
  sw x30, -8(x2)
  csrr x29, mcause
  bltz x29, 6f
  csrr x29, mepc
  addi x29, x29, 4
  csrw mepc, x29
  j 7f
6: li x30, 0x02000000
  slli x29, x28, 2
  add x30, x30, x29
  sw x0, 0(x30)
7: lw x30, -8(x2)
  lw x29, -4(x2)
  mret
.section .tohost,"aw",@progbits
.align 6
.globl tohost
tohost: .dword 0
.dword 0,0,0,0,0,0,0
.section .data
.align 6
pool:""")
for _ in range(2560): E(f".word {R.getrandbits(32)}")
E(f".align 6\ncount: .word 0\n.align 12\n.space {4096 * a.harts}\nstack_top: .space 64")
print("\n".join(out))
