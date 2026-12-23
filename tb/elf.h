// SPDX-License-Identifier: MIT
// Minimal ELF32 loader: copies PT_LOAD segments and looks up one symbol.
#pragma once
#include <cstdio>
#include <elf.h>
#include <stdexcept>
#include <string>
#include "iss.h"

inline uint32_t load_elf(const std::string &path, Ram &ram, const char *want) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) throw std::runtime_error("cannot open " + path);
    std::vector<uint8_t> d;
    uint8_t buf[65536];
    for (size_t n; (n = fread(buf, 1, sizeof buf, f)) > 0;) d.insert(d.end(), buf, buf + n);
    fclose(f);
    auto *eh = (Elf32_Ehdr *)d.data();
    if (d.size() < sizeof *eh || memcmp(eh->e_ident, ELFMAG, 4) || eh->e_machine != EM_RISCV) throw std::runtime_error("not a RISC-V ELF32");
    for (int i = 0; i < eh->e_phnum; i++) {
        auto *p = (Elf32_Phdr *)(d.data() + eh->e_phoff) + i;
        if (p->p_type != PT_LOAD || !p->p_filesz) continue;
        if (!ram.has(p->p_paddr) || !ram.has(p->p_paddr + p->p_memsz - 1)) throw std::runtime_error("segment outside RAM");
        memcpy(&ram.b[p->p_paddr - Ram::BASE], d.data() + p->p_offset, p->p_filesz);
    }
    auto *sh = (Elf32_Shdr *)(d.data() + eh->e_shoff);
    for (int i = 0; i < eh->e_shnum; i++) {
        if (sh[i].sh_type != SHT_SYMTAB) continue;
        auto *sy = (Elf32_Sym *)(d.data() + sh[i].sh_offset);
        const char *str = (const char *)d.data() + sh[sh[i].sh_link].sh_offset;
        for (size_t k = 0; k < sh[i].sh_size / sizeof *sy; k++)
            if (!strcmp(str + sy[k].st_name, want)) return sy[k].st_value;
    }
    return 0;
}
