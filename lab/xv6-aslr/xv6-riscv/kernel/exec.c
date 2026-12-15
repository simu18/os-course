#include "types.h"
#include "param.h"
#include "memlayout.h"
#include "riscv.h"
#include "spinlock.h"
#include "proc.h"
#include "defs.h"
#include "elf.h"

static int loadseg(pde_t *, uint64, struct inode *, uint, uint);
static int relocate(pagetable_t, struct inode *, struct elfhdr *, uint64,
                    uint64);

// map ELF permissions to PTE permission bits.
int
flags2perm(int flags)
{
  int perm = 0;
  if (flags & 0x1)
    perm = PTE_X;
  if (flags & 0x2)
    perm |= PTE_W;
  return perm;
}

//
// the implementation of the exec() system call
//
int
kexec(char *path, char **argv)
{
  char *s, *last;
  int i, off;
  uint64 argc, sz = 0, sp, ustack[MAXARG], stackbase;
  uint64 base = 0, stacktop;
  struct elfhdr elf;
  struct inode *ip;
  struct proghdr ph;
  pagetable_t pagetable = 0, oldpagetable;
  struct proc *p = myproc();

  begin_op();

  // Open the executable file.
  if ((ip = namei(path)) == 0) {
    end_op();
    return -1;
  }
  ilock(ip);

  // Read the ELF header.
  if (readi(ip, 0, (uint64)&elf, 0, sizeof(elf)) != sizeof(elf))
    goto bad;

  // Is this really an ELF file?
  if (elf.magic != ELF_MAGIC)
    goto bad;

  if ((pagetable = proc_pagetable(p)) == 0)
    goto bad;

  // ASLR: the program is linked to run at address 0. if the file is
  // marked "can be loaded anywhere" (ET_DYN, see mkfs/relocs.c), load
  // it at a random page instead and fix its absolute addresses below.
  // never at page 0, so that a null pointer access faults.
  int aslr = !p->noaslr;
  if (aslr && elf.type == ELF_TYPE_DYN)
    base = (1 + randbits(ASLR_CODE_BITS)) * PGSIZE;

  // Load program into memory.
  for (i = 0, off = elf.phoff; i < elf.phnum; i++, off += sizeof(ph)) {
    if (readi(ip, 0, (uint64)&ph, off, sizeof(ph)) != sizeof(ph))
      goto bad;
    if (ph.type != ELF_PROG_LOAD)
      continue;
    if (ph.memsz < ph.filesz)
      goto bad;
    if (ph.vaddr + ph.memsz < ph.vaddr)
      goto bad;
    if (ph.vaddr % PGSIZE != 0)
      goto bad;
    uint64 va = base + ph.vaddr; // where this segment goes
    if (va + ph.memsz < va || va + ph.memsz >= TRAPFRAME)
      goto bad;
    if (sz < va)
      sz = va; // pages below the segment stay unmapped
    uint64 sz1;
    if ((sz1 = uvmalloc(pagetable, sz, va + ph.memsz, flags2perm(ph.flags))) ==
        0)
      goto bad;
    sz = sz1;
    if (loadseg(pagetable, va, ip, ph.off, ph.filesz) < 0)
      goto bad;
  }
  if (base != 0 && relocate(pagetable, ip, &elf, base, sz) < 0)
    goto bad;
  iunlockput(ip);
  end_op();
  ip = 0;

  p = myproc();
  uint64 oldsz = p->sz;

  // Allocate some pages at the next page boundary.
  // Make the first inaccessible as a stack guard.
  // Use the rest as the user stack.
  sz = PGROUNDUP(sz);
  // ASLR: a random unmapped gap between the program and its stack.
  if (aslr)
    sz += randbits(ASLR_STACK_BITS) * PGSIZE;
  uint64 sz1;
  if ((sz1 = uvmalloc(pagetable, sz, sz + (USERSTACK + 1) * PGSIZE, PTE_W)) ==
      0)
    goto bad;
  sz = sz1;
  uvmclear(pagetable, sz - (USERSTACK + 1) * PGSIZE);
  sp = sz;
  stackbase = sp - USERSTACK * PGSIZE;

  // Copy argument strings into new stack, remember their
  // addresses in ustack[].
  for (argc = 0; argv[argc]; argc++) {
    sp -= strlen(argv[argc]) + 1;
    sp -= sp % 16; // riscv sp must be 16-byte aligned
    if (sp < stackbase)
      goto bad;
    if (copyout(pagetable, sz, sp, argv[argc], strlen(argv[argc]) + 1) < 0)
      goto bad;
    ustack[argc] = sp;
  }
  ustack[argc] = 0;

  // push a copy of ustack[], the array of argv[] pointers.
  sp -= (argc + 1) * sizeof(uint64);
  sp -= sp % 16;
  if (sp < stackbase)
    goto bad;
  if (copyout(pagetable, sz, sp, (char *)ustack, (argc + 1) * sizeof(uint64)) <
      0)
    goto bad;

  // a0 and a1 contain arguments to user main(argc, argv)
  // argc is returned via the system call return
  // value, which goes in a0.
  p->trapframe->a1 = sp;

  // Save program name for debugging.
  for (last = s = path; *s; s++)
    if (*s == '/')
      last = s + 1;
  safestrcpy(p->name, last, sizeof(p->name));

  // ASLR: the heap (sbrk) starts a random distance above the stack.
  // the pages in between belong to the process like the heap does:
  // they get memory lazily, only if the program ever touches them.
  stacktop = sz;
  if (aslr)
    sz += randbits(ASLR_HEAP_BITS) * PGSIZE;

  // Commit to the user image.
  oldpagetable = p->pagetable;
  p->pagetable = pagetable;
  p->sz = sz;
  p->lazystart = stacktop;
  // initial program counter = ulib.c:start(), moved by base.
  p->trapframe->epc = base + elf.entry;
  p->trapframe->sp = sp; // initial stack pointer
  proc_freepagetable(oldpagetable, oldsz);

  return argc; // this ends up in a0, the first argument to main(argc, argv)

bad:
  if (pagetable)
    proc_freepagetable(pagetable, sz);
  if (ip) {
    iunlockput(ip);
    end_op();
  }
  return -1;
}

// Load an ELF program segment into pagetable at virtual address va.
// va must be page-aligned
// and the pages from va to va+sz must already be mapped.
// Returns 0 on success, -1 on failure.
static int
loadseg(pagetable_t pagetable, uint64 va, struct inode *ip, uint offset,
        uint sz)
{
  uint i, n;
  uint64 pa;

  for (i = 0; i < sz; i += PGSIZE) {
    pa = walkaddr(pagetable, va + i);
    if (pa == 0)
      panic("loadseg: address should exist");
    if (sz - i < PGSIZE)
      n = sz - i;
    else
      n = PGSIZE;
    if (readi(ip, 0, (uint64)pa, offset + i, n) != n)
      return -1;
  }

  return 0;
}

// read section header number i of the ELF file.
static int
readsect(struct inode *ip, struct elfhdr *elf, uint i, struct secthdr *sh)
{
  if (i >= elf->shnum || elf->shentsize != sizeof(*sh))
    return -1;
  if (readi(ip, 0, (uint64)sh, elf->shoff + i * sizeof(*sh), sizeof(*sh)) !=
      sizeof(*sh))
    return -1;
  return 0;
}

// apply one relocation to a program linked at 0 but loaded at base.
// mkfs/relocs.c left only R_RISCV_64 in the file: an absolute 8-byte
// address stored in memory, for example a pointer in an initialized
// global array. the linker wrote it for base 0, so add base.
static int
fixone(pagetable_t pagetable, struct rela *r, uint64 base, uint64 sz)
{
  uint64 va, pa;

  if (ELF_R_TYPE(r->info) != R_RISCV_64) {
    printk("exec: relocation type %d not supported\n", ELF_R_TYPE(r->info));
    return -1;
  }
  va = base + r->offset;
  // inside the program, and aligned to 8, so it never crosses a page.
  if (va < base || va + 8 > sz || va % 8 != 0)
    return -1;
  if ((pa = walkaddr(pagetable, va)) == 0)
    return -1;
  *(uint64 *)(pa + va % PGSIZE) += base;
  return 0;
}

// the program in pagetable was linked to run at 0 but loaded at base.
// apply the relocations of every loaded section (the ones for debug
// info were removed at build time). sz is the end of the loaded
// image. returns 0, or -1 on error.
static int
relocate(pagetable_t pagetable, struct inode *ip, struct elfhdr *elf,
         uint64 base, uint64 sz)
{
  struct secthdr sh, target;
  struct rela r[16]; // read 16 relocations at a time
  uint64 off, n;

  for (int i = 0; i < elf->shnum; i++) {
    if (readsect(ip, elf, i, &sh) < 0)
      return -1;
    if (sh.type != ELF_SHT_RELA)
      continue;
    // the section these relocations patch must be loaded in memory.
    if (readsect(ip, elf, sh.info, &target) < 0 ||
        (target.flags & ELF_SHF_ALLOC) == 0)
      continue;
    if (sh.entsize != sizeof(struct rela))
      return -1;
    for (off = 0; off + sizeof(r[0]) <= sh.size; off += n * sizeof(r[0])) {
      n = (sh.size - off) / sizeof(r[0]);
      if (n > NELEM(r))
        n = NELEM(r);
      if (readi(ip, 0, (uint64)r, sh.offset + off, n * sizeof(r[0])) !=
          n * sizeof(r[0]))
        return -1;
      for (int j = 0; j < n; j++)
        if (fixone(pagetable, &r[j], base, sz) < 0)
          return -1;
    }
  }
  return 0;
}
