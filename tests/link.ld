/* SPDX-License-Identifier: MIT */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text : { *(.text.init) *(.text .text.*) }
  . = ALIGN(64);
  .rodata : { *(.rodata .rodata.*) }
  . = ALIGN(64);
  .tohost : { *(.tohost) }
  .data : { __global_pointer$ = . + 0x800; *(.data .data.* .sdata .sdata.*) }
  . = ALIGN(4);
  __bss_start = .;
  .bss (NOLOAD) : { *(.sbss .sbss.* .bss .bss.* COMMON) }
  . = ALIGN(16);
  __bss_end = .;
  __stack_top = . + 0x10000;
}
