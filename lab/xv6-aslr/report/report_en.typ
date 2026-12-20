#import "report_style.typ": report, title-page
#show: report.with(lang: "en")

// Link to the repository (branch lab-aslr).
#let repo = "https://github.com/simu18/os-course/tree/lab-aslr/lab/xv6-aslr"

#title-page(
  org: "ITMO University",
  faculty: "Faculty of Software Engineering and Computer Systems",
  work: "Laboratory work No. 4",
  topic: "XV6-17 «ASLR»",
  course: "Course «Operating Systems»",
  variant: "Task: address space layout randomization in xv6 (RISC-V)",
  done-label: "Performed by:",
  student: "Rahaman Md Afifur (Рахаман Мд Афифур)",
  group: "group P3330, ISU 407793",
  teacher-label: "Teacher:",
  teacher: "Klimenkov Sergey Viktorovich (Клименков Сергей Викторович)",
  city-year: "Saint Petersburg, 2026",
)

#set page(numbering: "1", number-align: center)
#counter(page).update(2)

#outline(title: "Contents", indent: auto, depth: 2)
#pagebreak()

= Task

The course task (`doc/lab/aslr.md` in `secs-dev/xv6-riscv`): xv6 loads every process at a
fixed address, so the addresses of code and data are known in advance. This makes attacks
such as return-to-libc and ROP possible. The task is to implement ASLR (address space layout
randomization) in xv6.

The task does not give a detailed specification, so I set these requirements:
+ The addresses of code, data, stack and heap change on every `exec()`.
+ Programs work at any address, including programs that store pointers in global data.
+ Page 0 is never mapped, so an access through a null pointer stops the process.
+ ASLR can be turned off for a process (for debugging and tests).
+ The existing tests (`usertests`) must still pass.

Repository: #link(repo), branch `lab-aslr`.

= Background

*Why fixed addresses are dangerous.* With a buffer overflow an attacker can replace a return
address on the stack. The attacker must write the address of something useful: a library
function (return-to-libc) or short pieces of existing code (ROP). If addresses are fixed, the
same exploit works every time. With ASLR the address must be guessed, and a wrong guess
usually leads to a page fault and the end of the process.

*Memory of an xv6 process.* User memory is described by one number `p->sz`: addresses
`[0, sz)` belong to the process. In the original xv6 the program is at address 0, then come
the guard page, the stack and the heap, which grows with `sbrk()`.

*Relative and absolute addresses.* Programs are linked for address 0. The code reaches
functions and variables relative to `pc` (`-mcmodel=medany`), so it stays correct when the
whole program is moved. But some addresses are stored in memory as full 8-byte values, for
example:
```c
char *argv[] = {"sh", 0};          // address of a string (user/init.c)
int (*ops[])(int) = {inc, twice};  // addresses of functions
```
The linker computed these values for address 0. After the program is moved by `base`, each of
them must become `value + base`. This correction is called *relocation*. The linker describes
each such place with a record of type `R_RISCV_64`.

= Implementation

== Design

#figure(
  ```
  before:                        with ASLR:

  0      code, data              0          hole (never mapped)
         guard page              base       code, data          base is random
         stack                              hole                random size
  sz     heap (sbrk) ->                     guard page
                                            stack
                                 lazystart  gap                 random size
                                 sz         heap (sbrk) ->
  ```,
  caption: [Memory of a process before and after the change],
)

#block(breakable: false, figure(
  table(
    columns: (auto, auto, 1fr),
    table.header([*What*], [*Random bits*], [*Range*]),
    [code and data (`base`)], [13], [page 1 … 8192, up to 32 MiB],
    [gap before the stack], [12], [0 … 4095 pages, up to 16 MiB],
    [gap between the stack and the heap], [12], [0 … 4095 pages, up to 16 MiB],
  ),
  caption: [Randomized regions (`kernel/param.h`)],
))

Decisions:
- *Relocations instead of PIE.* The linker of the course toolchain (`riscv64-unknown-elf`)
  answers `-pie not supported`. So programs are linked as before, but with `--emit-relocs`,
  which keeps the relocation records in the file. Linux uses the same method to randomize the
  x86 kernel (KASLR).
- *Code and data move together*, by one `base`: the code reaches the data relative to `pc`,
  so the distance between them must not change.
- *`base` is a whole number of pages*, because memory is mapped in pages, and it is at least
  one page, so address 0 is never valid.
- *Holes use no physical memory*: their pages are simply not mapped.
- *The number of bits is limited*, because the test `sbrkmuch` from `usertests` expects the
  heap to start below 100 MiB. The values can be changed in `kernel/param.h`.

== Changes in the code

#figure(
  table(
    columns: (2fr, 3fr),
    table.header([*File*], [*Change*]),
    [`kernel/exec.c`], [`kexec()`: random `base` and gaps; new functions `relocate()`, `fixone()`, `readsect()`],
    [`kernel/random.c`], [random number generator (new)],
    [`kernel/vm.c`], [`vmfault()`: holes are not filled with memory; `uvmcopy()`, `uvmunmap()`: empty 2 MiB blocks are skipped],
    [`kernel/proc.h`, `kernel/proc.c`], [fields `lazystart`, `noaslr`; they are copied by `fork()`],
    [`kernel/elf.h`, `kernel/param.h`], [ELF structures for relocations; number of random bits],
    [`kernel/sysproc.c`, `kernel/syscall.[ch]`, `user/usys.pl`, `user/user.h`], [system call `setaslr`, number 23],
    [`mkfs/relocs.c`], [build tool that prepares programs (new)],
    [`Makefile`], [linker flags, call of `mkfs/relocs`, new programs],
    [`user/aslrtest.c`, `user/aslrdemo.c`, `user/norand.c`], [tests, demo, start of a program without ASLR (new)],
    [`ci/test/…`, `.github/workflows/UserTests.yml`], [test suite `aslrtest` for CI on branch `lab-aslr`],
  ),
  caption: [Main changed files],
)

=== Preparing programs at build time

Programs are linked with `--no-relax --emit-relocs`. `--no-relax` forbids the linker to
replace `pc`-relative code with absolute addresses. Then the tool `mkfs/relocs` processes each
program:
+ it keeps only `R_RISCV_64` records, the only ones that need correction;
+ if it finds another kind of absolute address, the build stops with an error;
+ it marks the file as `ET_DYN` («can be loaded at any address»).

After that `objcopy` removes unneeded debug relocations and labels: a file in xv6 cannot be
larger than 268 KB.

=== Loading at a random address

In `kexec()` (`kernel/exec.c`) the kernel chooses the base, and every segment is loaded at
`base + ph.vaddr`:
```c
int aslr = !p->noaslr;
if (aslr && elf.type == ELF_TYPE_DYN)
  base = (1 + randbits(ASLR_CODE_BITS)) * PGSIZE;
```
When all segments are loaded, `relocate()` reads the records from the file and calls
`fixone()` for each of them. The main part of `fixone()`:
```c
va = base + r->offset;
// inside the program, and aligned to 8, so it never crosses a page.
if (va < base || va + 8 > sz || va % 8 != 0)
  return -1;
if ((pa = walkaddr(pagetable, va)) == 0)
  return -1;
*(uint64 *)(pa + va % PGSIZE) += base;
```
The kernel works with its own page table, so it finds the physical address of the page with
`walkaddr()` and writes there.

Then the gap before the stack is added to `sz` before the stack is allocated, and the gap
before the heap after it. The entry point is moved too:
```c
sz += randbits(ASLR_STACK_BITS) * PGSIZE;    // before the stack
...
stacktop = sz;
sz += randbits(ASLR_HEAP_BITS) * PGSIZE;     // before the heap
...
p->lazystart = stacktop;
p->trapframe->epc = base + elf.entry;
```

=== Holes and lazy allocation

In this version of xv6 the heap can be lazy: on a page fault below `p->sz` the function
`vmfault()` gives the process a new zero page. With ASLR there are holes below `p->sz`, and
they must not be filled; otherwise reading address 0 would succeed. So only addresses from
the top of the stack are lazy:
```c
if (va < myproc()->lazystart)
  return 0;
```

=== Random numbers

`kernel/random.c` uses the xorshift64\* generator. It starts from the `time` register, and
every call also mixes in the current `time`, so the result depends on the exact moment when
the program is started.

=== Turning ASLR off

`setaslr(0)` turns ASLR off for the next `exec()` of the process; children inherit the
setting. The program `norand` uses it: `norand aslrdemo` runs `aslrdemo` without ASLR, like
`setarch -R` in Linux.

`fork()` does not change addresses: the child is a copy of the parent, and all its pointers
must stay correct. A new layout appears only after `exec()`.

= Testing

== Environment

The course Docker image `vityamand/xv6` (Ubuntu 26.04 LTS, `riscv64-unknown-elf-gcc` 14.2.0,
QEMU 10.2.1), the same image as in the course CI. Host: MacBook Air M2.

== Tests

I wrote `user/aslrtest.c`:

#figure(
  table(
    columns: (auto, 1fr, 1fr),
    table.header([*Test*], [*What it does*], [*Fails if*]),
    [test0], [turns ASLR off, starts the program 3 times and compares the addresses], [the addresses differ],
    [test1], [starts the program 8 times with ASLR], [code, data, stack or heap never changes; code and data move by different distances; the program is in page 0],
    [test2], [calls `fork()` and checks the child], [the child has other addresses or another ASLR setting],
    [test3], [uses strings and functions through pointers stored in global arrays], [relocation is wrong],
    [test4], [the child reads address 0], [the child is not killed],
    [test5], [grows the heap with `sbrk` and `sbrklazy`, writes and reads], [the heap does not work],
  ),
  caption: [Tests in `aslrtest`],
)

Result (`aslrtest` in xv6, the lines `testN start` are omitted):
```
test0 passed
test1 passed
test2 passed
test3 passed
usertrap(): unexpected scause 0xd pid=19
            sepc=0x2e3536 stval=0x0
test4 passed
test5 passed
aslrtest finished
```
The message `unexpected scause 0xd` is expected in test4: the kernel reports a load page fault
at address `stval=0x0` and kills the child.

*Check that the tests find errors.* I made two wrong versions of the kernel on purpose.
Without `relocate()` the system does not start: `init: exec sh failed`, because the
pointer to the string `"sh"` in `init` is wrong. Without the `lazystart` check test4 fails:
reading address 0 returns 0. With the correct code all tests pass.

*Regression.* `./test-xv6.py -q usertests`: `ALL TESTS PASSED`. The format check
`make fmt-check` passes.

== Demonstration

`aslrdemo` prints the addresses of its own function, variables and heap block:
#block(breakable: false)[
```
$ aslrdemo
code   main     0x0000000001154000
data   &global  0x0000000001155008
rodata msg      0x0000000001154A38
stack  &local   0x00000000011A4FAC
heap   malloc   0x00000000011F0FF0
$ aslrdemo
code   main     0x0000000001C76000
data   &global  0x0000000001C77008
rodata msg      0x0000000001C76A38
stack  &local   0x00000000020DAFAC
heap   malloc   0x0000000002C95FF0
$ norand aslrdemo
code   main     0x0000000000000000
data   &global  0x0000000000001008
rodata msg      0x0000000000000A38
stack  &local   0x0000000000003FAC
heap   malloc   0x0000000000013FF0
```
]
With ASLR all addresses change on every start. The difference `&global - main` is always
`0x1008`, because code and data move together. The last three hexadecimal digits do not change
either: the shift is a whole number of pages.

== Check in the debugger

`make CPUS=1 qemu-gdb`, stop at the end of `kexec()` for `aslrdemo`:

#figure(
  table(
    columns: (auto, auto, 1fr),
    table.header([*Value*], [*Number*], [*Meaning*]),
    [`elf.entry`], [`0x92`], [entry point in the file],
    [`trapframe->epc`], [`0x128e092`], [entry point in memory, so `base = 0x128e000`],
    [`trapframe->sp`], [`0x20d1fe0`], [stack pointer, just below the top of the stack],
    [`lazystart`], [`0x20d2000`], [top of the stack],
    [`sz`], [`0x21f8000`], [start of the heap, 294 pages above the stack],
  ),
  caption: [State of the process after `exec`],
)

= Limitations

- The random numbers are not cryptographically strong: they depend on the timer, which can be
  partly predicted. A real system needs a hardware source of random numbers.
- There are few random bits. The code has 8192 possible positions, so an attacker who can
  restart the program many times can find the address by trying.
- One leaked address of code or data reveals `base`, and with it the whole program.
- After `fork()` the child has the same addresses as the parent (Linux does the same), so a
  server that creates children with `fork()` gives an attacker many attempts at one layout.
- The kernel itself is not randomized.

So ASLR does not remove a vulnerability; it only makes it harder to use. It should be combined
with other protection, such as a non-executable stack and stack canaries.

= Conclusion

I implemented ASLR for user programs in xv6. `exec()` loads a program at a random page and
leaves random gaps before the stack and before the heap. Pointers stored in the program are
corrected with the relocation records that the linker leaves in the file. Page 0 is never
mapped, so null pointer errors are detected immediately. All 6 tests in `aslrtest` pass, and
the quick set of `usertests` passes as before.

The work showed that changing the load address is not enough: the absolute addresses inside
the program must be corrected, and the rest of the kernel (lazy allocation, `fork`, freeing of
memory) must work correctly with holes in the address space.

= Appendix A. How to reproduce

#block(breakable: false)[
```
git clone -b lab-aslr https://github.com/simu18/os-course.git
cd os-course/lab/xv6-aslr/xv6-riscv
make clean && make qemu
# inside xv6:
aslrdemo
aslrdemo
norand aslrdemo
aslrtest
# exit QEMU: Ctrl-A, then X

# automatic tests:
sh ./ci/test/run.sh aslrtest
./test-xv6.py -q usertests
```
]
