# XV6-17 «ASLR» — defense preparation

Code: `OS/lab4/xv6-riscv`, branch **`lab-aslr`** (made from upstream `main`, separate from `lab-alarm`).
Committed as `8bcd419` and pushed to `simu18/os-course`, branch `lab-aslr`, folder `lab/xv6-aslr/`.

---

## 0. The 30-second pitch

**EN.** Before, xv6 loaded every program at address 0, so the place of every function, global variable, the stack and the heap was the same in every run. An attacker who finds a buffer overflow can then jump to a known address (return-to-libc, ROP). I made `exec()` place each program at a **random page** (code and data together), put a **random gap before the stack** and a **random gap before the heap**. The programs are linked at 0, so after loading I **fix every absolute pointer** stored in the program (relocations kept by `--emit-relocs`). Page 0 is now never mapped, so a null pointer access kills the process. A per-process switch `setaslr(0)` (program `norand`) turns it off, like Linux `setarch -R`.

**RU.** Раньше xv6 загружал каждую программу по адресу 0, поэтому адреса функций, глобальных переменных, стека и кучи были одинаковыми при каждом запуске. Атакующий с переполнением буфера мог прыгнуть на заранее известный адрес (return-to-libc, ROP). Я сделал так, что `exec()` кладёт программу на **случайную страницу** (код и данные вместе), оставляет **случайный промежуток перед стеком** и **случайный промежуток перед кучей**. Программы слинкованы по адресу 0, поэтому после загрузки ядро **исправляет все абсолютные указатели** внутри программы (релокации, сохранённые флагом `--emit-relocs`). Страница 0 больше никогда не отображается, поэтому обращение по нулевому указателю убивает процесс. Переключатель `setaslr(0)` (программа `norand`) выключает ASLR для процесса, как `setarch -R` в Linux.

---

## 1. The task

Task file `doc/lab/aslr.md` says only: xv6 loads every process at a fixed address, so offsets of code and data are known in advance; this makes return-to-libc and ROP attacks possible; ASLR removes these constants. **"Implement ASLR in xv6."** So the design was ours. What we randomize:

| Region | Before | Now |
|---|---|---|
| code + data | always at 0 | random page 1…8192 (up to 32 MiB) |
| stack | right after data | random gap 0…4095 pages (up to 16 MiB) before it |
| heap (sbrk start) | right after stack | random gap 0…4095 pages (up to 16 MiB) after the stack |
| page 0 | mapped (it was the code!) | never mapped → null access faults |

Entropy: 13 + 12 + 12 bits.

---

## 2. Background you must know

### 2.1 Memory layout of an xv6 process (Sv39, one page = 4096 bytes)

Before (upstream):
```
0           text (code) + rodata
            data, bss
            guard page   (mapped, but no PTE_U: user access faults)
            stack        (1 page, USERSTACK)
sz (heap)   sbrk() grows from here
...
TRAPFRAME   (kernel's, no PTE_U)
TRAMPOLINE
MAXVA = 2^38
```
xv6 describes user memory with one number, `p->sz`: "addresses `[0, sz)` belong to the process". `fork` copies `[0, sz)` (`uvmcopy`), `exit` frees it (`uvmfree`), `copyin/copyout` check `va < sz`.

After (ASLR):
```
0 .. base        HOLE (unmapped)            ← null page faults
base             text + rodata              ← random
                 data, bss
                 HOLE (random size)
                 guard page
                 stack
lazystart        (= top of stack)
                 random gap, lazy like the heap
sz               sbrk() starts here         ← random
```
Holes are just page-table entries that are not there. They cost **no memory**.

### 2.2 Why "link at 0, load anywhere" needs relocations

The compiler (`-mcmodel=medany`) makes code that reaches globals **relative to pc**: `auipc a0, hi(sym - pc)` + `addi a0, a0, lo(...)`. Calls are `jal`/`auipc+jalr` also relative. If the whole program moves by `base`, pc and the target move together, the difference stays the same → **code just works at any base**.

But some values are **absolute addresses stored in memory**, written by the linker for base 0:
- `char *argv[] = {"sh", 0};` (in `init.c`) — the array holds the address of the string;
- `int (*ops[])(int) = {inc, twice};` — function pointer table;
- `void *p = main;` — global initialized with an address;
- `switch` jump tables in `.rodata`.

These have relocation type **`R_RISCV_64`**. After moving, each one must become `value + base`. That is "relocation".

### 2.3 What is an ELF relocation

An entry `struct rela { offset; info; addend; }`: "at address `offset` there is a value of kind `type` (low 32 bits of `info`)". Normally the linker uses them while linking and throws them away. `ld --emit-relocs` keeps them in the final file, in sections `.rela.text`, `.rela.data`, `.rela.rodata`, `.rela.debug_*`.

Kinds we see in xv6 programs:

| Type | Meaning | After moving |
|---|---|---|
| `R_RISCV_64` (2) | absolute 8-byte address in memory | **must add base** |
| `PCREL_HI20/LO12`, `BRANCH`, `JAL`, `CALL(_PLT)`, `RVC_*` | relative to pc | correct already |
| `ADDn/SUBn`, `SETn`, `SUB6`, `32_PCREL` | difference of two addresses (jump tables in sh, debug info) | correct already |
| `RELAX`, `ALIGN`, `NONE` | hints for the linker | nothing to do |
| `HI20`, `LO12_I/S`, `R_RISCV_32` (absolute in code) | would break | **build stops** (never appear with medany + --no-relax) |

### 2.4 ET_EXEC vs ET_DYN

ELF header field `e_type`: `ET_EXEC` (2) = "load me at my link address", `ET_DYN` (3) = "I can be loaded anywhere" (Linux uses it for PIE programs and shared libraries). We mark prepared programs `ET_DYN`. A file left as `ET_EXEC` is still loaded at its link address (only the stack and heap get random gaps).

### 2.5 Why not just compile with -fPIE / -pie?

That is how Linux does it for programs. But the course toolchain in CI is `riscv64-unknown-elf` (bare-metal), and its linker says **`-pie not supported`** (I tried). So we used the method Linux uses for **its own kernel** (KASLR): link normally + `--emit-relocs`, a build-time tool extracts the absolute relocations (`arch/x86/tools/relocs.c`), the loader adds the offset.

---

## 3. Every change, file by file

### 3.1 `kernel/param.h:16-22` — how much randomness
```c
#define ASLR_CODE_BITS  13 // code+data base: 1..8192 pages (up to 32 MiB)
#define ASLR_STACK_BITS 12 // unmapped gap before the stack (up to 16 MiB)
#define ASLR_HEAP_BITS  12 // gap between stack and heap (up to 16 MiB)
```
Why not more bits: `usertests sbrkmuch` grows the heap to exactly 100 MiB and writes at `BIG-1`; it assumes the heap starts below 100 MiB. Max layout here ≈ 32+16+16 MiB + program = < 70 MiB. Also `sbrk` takes an `int`, so sizes must stay < 2 GiB. You can raise the bits; the code does not change.

### 3.2 `kernel/random.c` (new) — random numbers
- QEMU `virt` gives xv6 no hardware RNG, so: **xorshift64\*** generator.
- `randinit()` (called in `main.c:20`) seeds it from the `time` CSR (timer cycles since power on).
- `randbits(n)`: under a spinlock, XOR the current `r_time()` into the state (new entropy = the exact moment of this `exec`), do the xorshift step, multiply by a constant, return the **top** `n` bits (best mixed). `bits <= 0` returns 0 (shift by 64 would be undefined).
- Honest limitation: not cryptographic; the timer is partly predictable.

### 3.3 `kernel/proc.h:105-107` — two new fields
```c
uint64 lazystart; // end of the stack; only [lazystart, sz) is lazy
int noaslr;       // 1: exec() does not randomize (inherited by fork)
```
`proc.c:149-151` (allocproc) resets them; `proc.c:286-287` (kfork) copies them to the child (same memory → same layout, same setting); `proc.c:257-260` (growproc): if `sbrk` shrinks below `lazystart`, lower `lazystart` too.

### 3.4 `kernel/exec.c` — the heart
- **`:66-68` choose base.**
  ```c
  int aslr = !p->noaslr;
  if (aslr && elf.type == ELF_TYPE_DYN)
    base = (1 + randbits(ASLR_CODE_BITS)) * PGSIZE;
  ```
  `1 +` → never page 0 → null pointers fault. Whole pages → page offsets of everything stay the same (code needs this: `PGSIZE` alignment of segments).
- **`:82-93` load each segment at `base + vaddr`.** `if (sz < va) sz = va;` means pages below the segment are **not allocated** (upstream allocated from 0). Overflow/TRAPFRAME check added.
- **`:95` relocate** — only if moved (`base != 0`), while the inode is still locked (we read the relocation tables from the file).
- **`:108-110` stack gap** — `sz += randbits(...) * PGSIZE` *before* `uvmalloc` of guard+stack, so those pages are never mapped.
- **`:153-158` heap gap** — `stacktop = sz; sz += randbits(...)*PGSIZE;` The new `p->sz` is the start of the heap (`sbrk(0)`).
- **`:164-166` commit** — `p->lazystart = stacktop;` and **`epc = base + elf.entry`** (the entry point moved too).
- **`readsect` (:207)** reads section header `i` from the file (checks index and `shentsize`).
- **`fixone` (:225-240)** — one `R_RISCV_64`:
  ```c
  va = base + r->offset;                       // where the value lives now
  if (va < base || va + 8 > sz || va % 8 != 0) // inside program, aligned
    return -1;
  pa = walkaddr(pagetable, va);                // physical page (kernel can't use user va)
  *(uint64 *)(pa + va % PGSIZE) += base;      // write through the physical address
  ```
  Aligned to 8 ⇒ the 8 bytes cannot cross a page boundary ⇒ one `walkaddr` is enough. We write through the physical address, so read-only pages (`.rodata` jump tables) can be fixed too. Any other type → `printk` + exec fails (defense in depth; the build tool already guarantees only type 2).
- **`relocate` (:248-279)** — for every `SHT_RELA` section whose target section has `SHF_ALLOC` (is loaded), read entries 16 at a time with `readi` (small buffer on the 4 KiB kernel stack) and call `fixone`.

### 3.5 `kernel/vm.c` — two changes
- **`:476` `vmfault`**: `if (va < myproc()->lazystart) return 0;`
  This fork of xv6 has **lazy sbrk**: a page fault at `va < sz` on an unmapped page gets a fresh zero page. With ASLR there are now holes **inside** `[0, sz)` (below `base`, before the stack). Without this line, touching address 0 would quietly get a zero page — the null-pointer check and `usertests copyout` (which expects `read(fd, 0, ...)` to fail) would break. Only above the stack is lazy.
- **`:206` (uvmunmap) and `:313` (uvmcopy)**: if there is no last-level page table for this address, skip the whole 2 MiB block it would cover (`L1ROUNDDOWN`, `L1SIZE` in `riscv.h`). Holes can be tens of MiB; checking them page by page on every `fork`/`exit` would be slow.

### 3.6 `kernel/elf.h` — ELF structures
`ELF_TYPE_EXEC/DYN`, `struct secthdr` (section header), `ELF_SHT_RELA`, `ELF_SHF_ALLOC`, `struct rela`, `ELF_R_TYPE()`, the RISC-V relocation numbers. Used by both the kernel and `mkfs/relocs.c`.

### 3.7 `mkfs/relocs.c` (new, runs on the build machine like `mkfs`)
1. Reads the linked program into memory.
2. For each `RELA` section of a **loaded** section: keeps `R_RISCV_64`, drops the movable kinds, and **stops the build** with an error for anything absolute it can't fix.
3. Shrinks `sh_size` to what is kept.
4. Sets `e_type = ET_DYN`.

### 3.8 `Makefile:109-126, 136-140, 156-157`
```make
ULDFLAGS = --no-relax --emit-relocs
define aslrprep
	mkfs/relocs $(1)
	$(OBJCOPY) --remove-section='.rela.debug*' $(1)
	$(OBJCOPY) --discard-locals $(1)
endef
```
- `--emit-relocs`: keep relocations in the output.
- `--no-relax`: linker relaxation could rewrite `auipc+addi` into absolute/x0-relative forms when addresses are small (our programs are at 0!) — those would break after moving.
- Why the two `objcopy` passes: size. xv6 file max is **268 KB** (`MAXFILE` = 12 direct + 256 indirect blocks) and `fs.img` is 2000 blocks. With all relocations `_usertests` was 1.1 MB. Debug relocations are never loaded → removed. `--emit-relocs` also keeps thousands of compiler labels (`.L*`) in the symbol table → `--discard-locals`. It must be a **second** pass: in one pass objcopy still counted them as used by the debug relocations it was deleting. Result: `_usertests` 212 KB, all programs 1.24 MB (upstream 1.46 MB).

### 3.9 System call `setaslr` (`sysproc.c:113-127`, number 23)
`setaslr(on)` sets `p->noaslr = !on`, returns the old value. Applies to the next `exec` of this process and is inherited by `fork`. Wired like any syscall: `syscall.h`, `syscall.c` table, `usys.pl` stub, `user.h`.

### 3.10 User programs
- `user/aslrdemo.c` — prints addresses of `main`, a global, a string pointer, a local, a `malloc` block.
- `user/norand.c` — `norand prog args`: `setaslr(0); exec(prog)` (like `setarch -R`).
- `user/aslrtest.c` — tests (section 5).

### 3.11 CI
`ci/test/suite/custom.py` `ASLRTEST` suite (test4 also expects the kernel's `usertrap(): unexpected scause 0xd` + `sepc=... stval=0x0` lines — that is the child being killed for reading address 0); `ci/test/main.py` registers it; `.github/workflows/UserTests.yml` runs `sh ./ci/test/run.sh aslrtest` when the branch is `lab-aslr`.

---

## 4. One exec, step by step, with real numbers (gdb)

`make CPUS=1 qemu-gdb`, gdb: `break kexec if $_streq(path, "aslrdemo")`, then `break exec.c:168` (after commit):

| value | number | meaning |
|---|---|---|
| ELF entry (file) | `0x92` | `start()` at link time |
| `trapframe->epc` | `0x128e092` | ⇒ base = `0x128e000` (page 4750 of 8192) |
| `main` in file / in run | `0x0` / `0x128e000` | moved by base |
| `global` in file / in run | `0x1008` / `0x128f008` | same base: code and data together |
| `trapframe->sp` | `0x20d1fe0` | argv strings pushed below stack top |
| `lazystart` (stack top) | `0x20d2000` | stack gap ≈ 0xe40 pages after the program |
| `sz` (heap start) | `0x21f8000` | heap gap = 0x126 = 294 pages |

---

## 5. Tests (`aslrtest`) — all pass, plus `usertests -q` ALL TESTS PASSED

| test | what | how |
|---|---|---|
| test0 | ASLR off ⇒ same layout every time | `setaslr(0)`, exec `aslrtest child` 3×, child writes its 4 addresses through a pipe |
| test1 | ASLR on ⇒ code, data, stack, heap all change; code and data move by the **same whole pages**; never page 0; order code < stack < heap | 8 execs |
| test2 | `fork` keeps layout and the setting | child: `setaslr(1)` must return 0, `&global` same as parent |
| test3 | relocated pointers work | `names[]` strings, `ops[]` function pointers, `mainptr == main` |
| test4 | null page is unmapped | child reads `*(char*)0` → must be killed (exit status -1). In upstream xv6 this **succeeds** (code is at 0) |
| test5 | heap still works eagerly and lazily | `sbrk`, `sbrklazy`, write/read, shrink |

**Mutation checks (proof the tests are not empty):**
1. Skip `relocate()` → system can't even start: `init: exec sh failed` forever (init's `argv = {"sh",0}` holds an un-fixed pointer).
2. Remove the `lazystart` check in `vmfault` → test4 fails: reading 0 printed `0` (kernel gave a zero page).

**Other suites** (dumptests, alloctest, cowtest, lazytests) fail the same way on unmodified `main` (those are other labs) — checked.

---

## 6. Demo at the defense

```bash
make qemu
```
```
$ aslrdemo          ← run 2–3 times: every address changes
$ norand aslrdemo   ← twice: identical, code at 0x0
$ aslrtest          ← all 6 tests
$ echo hi | grep h  ← normal programs (sh, pipes) still work
```
Real output:
```
$ aslrdemo
code   main     0x0000000001B43000
data   &global  0x0000000001B44008
stack  &local   0x000000000298FFAC
heap   malloc   0x00000000031DBFF0
$ aslrdemo
code   main     0x0000000000551000
data   &global  0x0000000000552008
...
$ norand aslrdemo
code   main     0x0000000000000000
data   &global  0x0000000000001008
stack  &local   0x0000000000003FAC
heap   malloc   0x0000000000013FF0
```
Point out: `&global - main` is always `0x1008` (one base for the whole image).

Show the relocations: `riscv64-linux-gnu-readelf -h user/_aslrdemo | grep Type` → `DYN`; `readelf -r user/_init` → one `R_RISCV_64` at `0x1000` (that is `argv[0]` → `"sh"`).

Debugging user code with ASLR in gdb: run it as `norand prog` (symbols match), or `add-symbol-file user/_prog -o <base>`.

---

## 7. Design decisions (and why)

1. **Relocations instead of PIE** — the CI linker can't do `-pie`; this is the Linux KASLR method. Kernel code stays tiny (only add `base`).
2. **One base for code+data** — they reference each other pc-relatively; moving them apart would need much more relocation work. Linux PIE also moves the whole image as one.
3. **Whole pages** — mapping works per page; segments must stay page-aligned.
4. **Page 0 never mapped** — `base >= 1 page`: bonus null-pointer protection.
5. **Holes instead of mapped padding** — no memory cost.
6. **`lazystart` check** — keeps holes as real faults with lazy sbrk.
7. **Gap between stack and heap is lazy, not a hole** — `usertests sbrk8000` writes the byte just below `sbrk(0)` and expects it to work (upstream it was the stack top). First version made it a hole and that test failed; now it's like heap memory (gets a page only if touched). The heap start is still random.
8. **Per-process switch inherited by fork** — like Linux `personality(ADDR_NO_RANDOMIZE)` / `setarch -R`; needed for debugging and for test0.
9. **Build-time tool + kernel check** — tool refuses bad programs at build time; kernel still refuses anything except `R_RISCV_64`.
10. **Entropy limited** — to keep upstream usertests valid; configurable.

---

## 8. Limitations (say them before the teacher does)

- **Weak randomness**: time-based xorshift, no hardware RNG. A real system uses a hardware source (RISC-V Zkr `seed` CSR, virtio-rng).
- **Low entropy** (13/12/12 bits) vs Linux x86-64 (~28 bits for mmap/PIE, ~22 for stack). Brute force of 8192 tries is realistic if crashes are free and the program restarts.
- **`fork` does not re-randomize** (same as Linux): every child of a server has the parent's layout → "fork-oracle" brute force (BROP attack).
- **No sub-page randomization** of the stack pointer (Linux randomizes low bits too); USERSTACK is only 1 page.
- **One base for the whole image**: one leaked code pointer reveals everything (data too). No shared libraries in xv6, so there is nothing else to randomize separately.
- **Kernel itself is not randomized** (no KASLR); trampoline/trapframe are at fixed addresses (but not user-accessible: no PTE_U).
- Info leaks defeat ASLR completely (a printed pointer = base).

---

## 9. Questions from the official list (EN + RU)

**Q1. Why are fixed addresses a security threat? How does randomization make exploitation harder?**
EN: An exploit (stack overflow → overwrite return address) must put the address of something useful (a function like `system`, ROP gadgets, the shellcode buffer) into memory. With fixed addresses those are constants: the same exploit works on every machine and every run. With ASLR the attacker must guess: a wrong guess usually crashes the process (jump into a hole → page fault). Probability of one guess = 2^-bits.
RU: Эксплойт (переполнение стека → перезапись адреса возврата) должен записать адрес чего-то полезного (функции, ROP-гаджетов, буфера с шеллкодом). При фиксированных адресах это константы — эксплойт работает всегда. С ASLR адрес нужно угадать; неверная догадка обычно роняет процесс (переход в дыру → page fault). Вероятность угадать с одной попытки = 2^-бит.

**Q2. Which regions can be randomized? Why isn't it enough to change the program start address?**
EN: Code+data (base), stack, heap, in Linux also mmap area / shared libraries, vDSO, and the kernel (KASLR). Just changing the start (entry) is not enough: the program contains **absolute addresses** made for the link address (pointer tables, `argv` arrays, jump tables). If you only move it, those point into the old place → crash. They must be relocated (or the code must be fully position-independent, PIE). And stack/heap are separate regions; moving code does not move them independently.
RU: Код+данные, стек, куча; в Linux ещё mmap/библиотеки, vDSO, само ядро (KASLR). Недостаточно поменять адрес начала: в программе есть **абсолютные адреса**, вычисленные линкером для адреса 0 (таблицы указателей, массив `argv`, таблицы переходов). После сдвига они указывают на старое место. Их нужно релоцировать. Стек и куча — отдельные области, их сдвигаем отдельно.

**Q3. How must exec() take random placement into account? What happens to absolute addresses without correction?**
EN: `exec` chooses base, loads each segment at `base + vaddr`, sets `epc = base + entry`, then adds `base` to every `R_RISCV_64` value. Without correction: demonstrated — `init`'s `argv[0]` still points to `0xa58` (now an unmapped hole), so `exec("sh", argv)` fails and the system never gets a shell. In other programs function-pointer calls would jump into holes → page fault.
RU: `exec` выбирает base, грузит сегменты по `base + vaddr`, ставит `epc = base + entry` и прибавляет base ко всем `R_RISCV_64`. Без коррекции (проверено): `argv[0]` у `init` указывает на `0xa58` — это дыра, `exec("sh")` не работает, shell не запускается.

**Q4. Should parent and child have the same layout after fork()? What changes after exec()?**
EN: Yes, after `fork` the child is a copy: same page table contents, same pointers on stack and in registers — it *must* have the same layout, otherwise all saved pointers would be wrong (`uvmcopy` copies `[0, sz)` and `lazystart` is copied). `exec` builds a brand-new address space → new random base/gaps (test1). Downside: fork servers give a brute-force oracle.
RU: Да, после `fork` ребёнок — копия, все указатели в памяти и регистрах должны остаться верными, поэтому раскладка та же. `exec` строит новое адресное пространство — новые случайные адреса. Минус: форкающие серверы позволяют подбирать адрес (BROP).

**Q5. Why doesn't ASLR give full protection? How do the number of random bits and leaks affect it?**
EN: (1) Few bits → brute force (8192 tries for our code base; 32-bit Linux had only 8 bits for mmap → minutes). (2) **Info leak**: one leaked pointer (format string bug, uninitialized memory) gives base → all addresses (one base for the whole image). (3) Partial overwrite: low 12 bits are never random (page offset), overwriting only the low bytes of a pointer works without knowing base. (4) Non-randomized parts (kernel, trampoline). (5) Heap spraying / JIT spraying. ASLR is a *probabilistic* defense; it is combined with NX (W^X), stack canaries, CFI.
RU: (1) Мало бит → перебор. (2) **Утечка адреса** — один указатель раскрывает base и всё остальное. (3) Частичная перезапись младших байт (младшие 12 бит не случайны). (4) Нерандомизированные части. ASLR — вероятностная защита, её комбинируют с NX, канарейками, CFI.

---

## 10. Extra questions you may get

- **Why must the base be page-aligned?** Mapping is per page; segments in ELF are page-aligned (`ph.vaddr % PGSIZE == 0` checked); `pc`-relative code needs the same page offsets.
- **Why does the code work without relocating `.text`?** `-mcmodel=medany` ⇒ `auipc`-based (pc-relative) addressing; `--no-relax` keeps it that way.
- **What is in `.rela.data` of `init`?** One `R_RISCV_64` at `0x1000` = `argv[0]`, value `0xa58` = address of `"sh"` in `.rodata`.
- **Why `walkaddr` and write via physical address?** The kernel runs on its own page table; user addresses are not mapped there. Also `.rodata` is read-only for the user — the kernel writes through the physical page anyway.
- **What if a relocation crosses a page?** It can't: we require 8-byte alignment.
- **Where does randomness come from?** `time` CSR + xorshift64*; why top bits.
- **What does `norand` do and why inherited by fork?** Linux `setarch -R` = `personality(ADDR_NO_RANDOMIZE)`, inherited so that a shell started with it runs everything non-random.
- **How is it different from Linux PIE?** Linux: compiler `-fPIE`, linker `-pie` makes `ET_DYN` with `.rela.dyn` of `R_*_RELATIVE` entries; the dynamic loader `ld.so` (or the kernel for static-pie) applies them. Ours: `--emit-relocs` + build tool + kernel applies `R_RISCV_64` (the same idea, `RELATIVE` ≈ "add base").
- **KASLR?** Same for the kernel image; Linux x86 does it with `--emit-relocs` + `arch/x86/tools/relocs` — exactly our approach for user programs.
- **What did you have to change because of lazy allocation?** `vmfault` `lazystart` check.
- **Why skip 2 MiB in uvmcopy/uvmunmap?** Holes; a missing last-level page table means 512 pages are unmapped.
- **Cost?** Exec reads a few hundred relocations (usertests: 146+3); memory cost = only page-table pages.
- **What happens with `sbrk` shrinking into the stack?** Same as upstream (allowed, program's problem); `lazystart` follows down.

---

## 11. Cheat sheet (where to point in the code)

| Question | File:line |
|---|---|
| choose random base | `kernel/exec.c:66-68` |
| load segment at base | `kernel/exec.c:82-93` |
| call relocation | `kernel/exec.c:95` |
| stack gap | `kernel/exec.c:108-110` |
| heap gap, lazystart, epc | `kernel/exec.c:153-166` |
| fix one pointer | `kernel/exec.c:225-240` |
| walk relocation sections | `kernel/exec.c:248-279` |
| holes must fault | `kernel/vm.c:476` |
| skip empty 2 MiB | `kernel/vm.c:206, 313` |
| fields | `kernel/proc.h:106-107` |
| fork copies them | `kernel/proc.c:286-287` |
| random | `kernel/random.c` |
| entropy constants | `kernel/param.h:16-22` |
| build tool | `mkfs/relocs.c` |
| link flags | `Makefile:109-126` |
| syscall | `kernel/sysproc.c:113-127` |

---

## 12. What's left

- [ ] Confirm ASLR is still available for you (the task list marks only Shebang/Alarm "для нового выбора"); confirm its size (L).
- [ ] Build and run once in your Ubuntu VM (`make clean && make qemu`, then `aslrtest`). The VM uses `riscv64-linux-gnu-*`; the CI uses `riscv64-unknown-elf-*` — I tested only the CI one.
- [x] Commit on `lab-aslr` and push to `simu18/os-course`.
- [ ] Open the PR. (CI for xv6 does not run from a subfolder; a green run needs a fork of `secs-dev/xv6-riscv`.)
- [x] Report (EN/RU): `OS/lab4/report/`.
