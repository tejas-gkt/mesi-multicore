# SPDX-License-Identifier: MIT
# Every hart gets its own 4 KiB stack and enters main(hart). Hart 0 clears .bss first.
.section .text.init
.globl _start
_start:
  .irp r, 5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  li   x\r, 0                 # registers power up undefined; make runs comparable with the model
  .endr
.option push
.option norelax
  la   gp, __global_pointer$
.option pop
  la   t0, trap
  csrw mtvec, t0
  csrr a0, mhartid
  la   sp, __stack_top
  slli t0, a0, 12
  sub  sp, sp, t0
  la   t2, ready
  bnez a0, 3f
  la   t0, __bss_start
  la   t1, __bss_end
1: bgeu t0, t1, 2f
  sw   zero, 0(t0)
  addi t0, t0, 4
  j    1b
2: li  t0, 1
  fence
  sw   t0, 0(t2)
3: lw  t0, 0(t2)
  beqz t0, 3b
  fence
  call main
  csrr t0, mhartid
  bnez t0, 4f                 # only hart 0 reports
  fence
  slli a0, a0, 1
  ori  a0, a0, 1
  la   t0, tohost
  sw   a0, 0(t0)
4: j   4b
.align 2
trap:
  li   a0, 99
  slli a0, a0, 1
  ori  a0, a0, 1
  la   t0, tohost
  sw   a0, 0(t0)
  j    trap
.section .data
.align 6
ready: .word 0
.space 60
.section .tohost,"aw",@progbits
.align 6
.globl tohost
tohost: .dword 0
.space 56
