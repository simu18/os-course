// relocs: prepare a user program for ASLR. Runs on the build machine,
// like mkfs.
//
// The program is linked to run at address 0 with --emit-relocs, so
// the file lists every place where the linker wrote an address.
// When exec() loads the program at a random base instead, only
// absolute addresses stored in memory (R_RISCV_64, for example a
// pointer in a global array) need fixing. pc-relative code and
// differences of two addresses stay correct when everything moves
// by the same amount. This tool:
//   1. checks that the program has no other kind of absolute address
//      (if it has, the build stops: the program could not be moved);
//   2. keeps only the R_RISCV_64 relocations, so the file stays small;
//   3. marks the file ET_DYN, "can be loaded at any address".
// Linux prepares its own kernel for KASLR the same way
// (arch/x86/tools/relocs.c).

#include <stdio.h>
#include <stdlib.h>

#include "kernel/types.h"
#include "kernel/elf.h"

// is a relocation of this type still correct after the whole program
// moves? (relative to pc, or a difference of two addresses in it.)
static int
movable(uint32 type)
{
  switch (type) {
  case R_RISCV_NONE:
  case R_RISCV_BRANCH:
  case R_RISCV_JAL:
  case R_RISCV_CALL:
  case R_RISCV_CALL_PLT:
  case R_RISCV_PCREL_HI20:
  case R_RISCV_PCREL_LO12_I:
  case R_RISCV_PCREL_LO12_S:
  case R_RISCV_ADD8 ... R_RISCV_SUB64: // ADDn/SUBn pairs: differences
  case R_RISCV_ALIGN:
  case R_RISCV_RVC_BRANCH:
  case R_RISCV_RVC_JUMP:
  case R_RISCV_RELAX:
  case R_RISCV_SUB6 ... R_RISCV_32_PCREL: // SUB6, SETn: differences
  case R_RISCV_PLT32:
    return 1;
  default:
    return 0;
  }
}

static void
die(char *file, char *msg)
{
  fprintf(stderr, "relocs: %s: %s\n", file, msg);
  exit(1);
}

int
main(int argc, char *argv[])
{
  if (argc != 2) {
    fprintf(stderr, "usage: relocs user/_prog\n");
    exit(1);
  }
  char *file = argv[1];

  // read the whole file into memory.
  FILE *f = fopen(file, "r+b");
  if (f == 0)
    die(file, "cannot open");
  fseek(f, 0, SEEK_END);
  long size = ftell(f);
  rewind(f);
  char *buf = malloc(size);
  if (buf == 0 || fread(buf, 1, size, f) != size)
    die(file, "cannot read");

  struct elfhdr *elf = (struct elfhdr *)buf;
  if (size < sizeof(*elf) || elf->magic != ELF_MAGIC)
    die(file, "not an ELF file");
  if (elf->shentsize != sizeof(struct secthdr) ||
      elf->shoff + elf->shnum * sizeof(struct secthdr) > size)
    die(file, "bad section headers");
  struct secthdr *sh = (struct secthdr *)(buf + elf->shoff);

  for (int i = 0; i < elf->shnum; i++) {
    // only relocations for sections that are loaded into memory;
    // the ones for debug info are never used by exec().
    if (sh[i].type != ELF_SHT_RELA || sh[i].info >= elf->shnum)
      continue;
    if ((sh[sh[i].info].flags & ELF_SHF_ALLOC) == 0)
      continue;
    if (sh[i].offset + sh[i].size > size)
      die(file, "bad relocation section");

    struct rela *r = (struct rela *)(buf + sh[i].offset);
    int n = sh[i].size / sizeof(struct rela);
    int kept = 0;
    for (int j = 0; j < n; j++) {
      uint32 type = ELF_R_TYPE(r[j].info);
      if (type == R_RISCV_64) {
        r[kept++] = r[j]; // exec() fixes these
      } else if (!movable(type)) {
        fprintf(stderr,
                "relocs: %s: relocation type %d at 0x%lx is an absolute "
                "address that exec() cannot fix\n",
                file, type, (unsigned long)r[j].offset);
        exit(1);
      }
    }
    sh[i].size = kept * sizeof(struct rela);
  }

  elf->type = ELF_TYPE_DYN; // "can be loaded at any address"

  rewind(f);
  if (fwrite(buf, 1, size, f) != size)
    die(file, "cannot write");
  fclose(f);
  return 0;
}
