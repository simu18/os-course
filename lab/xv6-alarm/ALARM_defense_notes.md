# XV6-21 «Alarm» — full preparation guide

Code: `lab3/xv6-riscv`, branch `lab-alarm`.
Everything here was checked on the real code: build, `alarmtest`, `alarmdemo`,
gdb session, `usertests`.

How to use this guide:
1. Read Part 1–3 first (what, background, what we did). Draw the diagram from Part 4 on paper.
2. Open the code next to Part 3 and read every changed line.
3. Practice the demo from Part 8 two times.
4. Answer the questions in Part 9 out loud, without looking.

---

## Part 0. The 30-second answer: "What is your lab about?"

> "I added two system calls to xv6: `sigalarm(n, handler)` and `sigreturn()`.
> After `sigalarm`, the kernel counts timer ticks while the process runs. Every
> `n` ticks it interrupts the program and runs the handler function in user
> mode. To do that, in `usertrap()` I save a copy of all user registers and
> change the return address `epc` to the handler. When the handler calls
> `sigreturn()`, the kernel copies the saved registers back, and the program
> continues exactly where it was. It is a very small version of UNIX signals
> such as `SIGALRM`."

RU:
> «Я добавил в xv6 два системных вызова: `sigalarm(n, handler)` и `sigreturn()`.
> Ядро считает тики таймера процесса; каждые `n` тиков оно прерывает программу
> и запускает обработчик в пользовательском режиме. Для этого в `usertrap()` я
> сохраняю копию всех регистров и подменяю адрес возврата `epc` на адрес
> обработчика. `sigreturn()` восстанавливает регистры, и программа продолжает
> работу с того же места. Это упрощённая версия сигналов UNIX (`SIGALRM`).»

---

## Part 1. The task

### 1.1 What the course doc says (`doc/lab/alarm.md`, translated)
> Right now in xv6, a process blocked in `read` or another long operation has
> no way to stop waiting after a timeout: it hangs forever if no data comes.
> `alarm` delivers a signal to a process after a given time. It is used for
> timeouts on blocking calls, for `sleep()` and for watchdog timers.
> **Task:** the MIT 6.828 (2019) lab "syscall", part *Alarm*.

### 1.2 What the MIT lab asks (the real requirements)
- Add the system call `sigalarm(interval, handler)`. After every `interval`
  ticks of CPU time that the process uses, the kernel must call `handler`.
  When `handler` returns, the program continues where it stopped.
- Add `sigreturn()`. The handler must call it at its end.
- `sigalarm(0, 0)` means "stop the alarm".
- The program must continue with **all registers unchanged** (test1).
- The handler must **not be called again while it is still running** (hint
  "prevent re-entrant calls").
- `usertests` must still pass (we didn't break anything).

### 1.3 What we added on top (our own decisions, be ready to explain)
| Extra | Why |
|---|---|
| `sigreturn` returns the saved `a0` | without this, the `a0` register of the interrupted code becomes the return value of `sigreturn` (test3 proves it) |
| `sigreturn` without an active alarm returns -1 | there is nothing to restore; copying an old/empty `alarm_tf` would jump to a random place |
| negative interval → -1 | invalid argument |
| alarm is off in a `fork()` child | like Linux: the child doesn't inherit pending alarms |
| alarm is off after `exec()` | the handler address belongs to the old program and means nothing now |
| our own `alarmtest.c` (6 tests) | the course repo has no alarmtest; MIT's had test0/test1 |
| `alarmdemo.c` | visual demo: prints dots and `alarm!` |
| CI suite `alarmtest` | so GitHub CI checks it on branch `lab-alarm` |

---

## Part 2. Background you MUST know (in easy words)

### 2.1 Privilege modes of RISC-V
| Mode | Who runs there in xv6 | Can do |
|---|---|---|
| **M** (machine) | only `start.c` at boot | everything; sets up timer and gives control to S |
| **S** (supervisor) | the xv6 kernel | page tables, CSRs `s*`, devices |
| **U** (user) | programs: `sh`, `alarmtest`… | only normal instructions; for anything else → `ecall` |

A user program **cannot** jump into the kernel by itself. It can only enter the
kernel through a **trap**.

### 2.2 Three kinds of trap (all go to the same place)
1. **System call:** the program runs `ecall` on purpose. `scause = 8`.
2. **Exception:** something went wrong, for example a page fault. `scause = 13` (load) or `15` (store).
3. **Interrupt:** a device wants attention: timer (`scause = 0x8000000000000005`), UART/disk (`...9`).
   The top bit = 1 means "interrupt".

### 2.3 Important CSRs (special registers)
| CSR | Meaning |
|---|---|
| `stvec` | address where the CPU jumps on a trap (`uservec` while in user mode) |
| `sepc` | the pc where the trap happened (where to return) |
| `scause` | why the trap happened |
| `sstatus` | `SPP` bit = which mode we came from, `SPIE` = interrupts enabled after `sret` |
| `satp` | the current page table |
| `sscratch` | a free register, the trampoline uses it to save `a0` for a moment |
| `stimecmp` | "give me a timer interrupt when `time` reaches this value" |

`sret` = "return from trap": go to the mode in `SPP`, jump to `sepc`.

### 2.4 The timer and "ticks"
- `start.c: timerinit()` → `w_stimecmp(r_time() + 1000000)`.
- In QEMU `time` counts at 10 MHz, so 1,000,000 = **0.1 s**. One tick ≈ 0.1 s.
- Each CPU (hart) has its own timer. In `clockintr()` each CPU asks for the
  next interrupt. Only CPU 0 increases the global counter `ticks`.
- `devintr()` returns **2** for a timer interrupt. That is why the code checks `which_dev == 2`.

### 2.5 The trap path from user mode (step by step)
```
user mode: some instruction at pc = X
   │ trap (ecall / interrupt / fault)
   ▼  hardware: sepc = X, scause = reason, mode = S, pc = stvec
trampoline.S  uservec:
   - csrw sscratch, a0           (free a0)
   - a0 = TRAPFRAME              (same virtual address in every process)
   - sd ra..t6 -> trapframe      (save 31 user registers)
   - load kernel sp, hartid, satp, address of usertrap from trapframe
   - switch to kernel page table, jump to usertrap()
   ▼
trap.c  usertrap():
   - trapframe->epc = sepc
   - scause == 8 ? syscall : devintr() ? device : page fault ? : kill
   - [OUR ALARM CODE HERE]
   - timer? -> yield() (let another process run)
   - prepare_return(): stvec = uservec, sstatus.SPP = user, sepc = trapframe->epc
   ▼
trampoline.S  userret:
   - switch to user page table
   - ld ra..t6 <- trapframe       (restore 31 registers)
   - sret  -> user mode, pc = sepc
```
**Key idea of the whole lab:** on the way back, the CPU jumps to
`trapframe->epc` and loads registers from `trapframe`. So **whoever changes the
trapframe changes what the user program does next.** We change `epc` to make it
"return" into the handler.

### 2.6 What is the trapframe?
- `struct trapframe` in `kernel/proc.h`: 5 kernel fields (`kernel_satp`,
  `kernel_sp`, `kernel_trap`, `epc`, `kernel_hartid`) + 31 user registers.
  36 × 8 bytes = **288 bytes**.
- One page per process. `p->trapframe` is the kernel's pointer to it. In the user
  page table it is mapped at `TRAPFRAME` (just below `TRAMPOLINE`), **without
  `PTE_U`**, so the user program can't read or change it.

### 2.7 How a system call works in xv6 (the syscall part of the lab)
1. `user/user.h`: `int sigalarm(int ticks, void (*handler)());` — the C prototype.
2. `user/usys.pl` generates `usys.S`:
   ```asm
   sigalarm:
     li a7, SYS_sigalarm   # number 23 into a7
     ecall                 # trap into the kernel
     ret
   ```
   Arguments are already in `a0`, `a1` (RISC-V calling convention).
3. Kernel: `usertrap` → `scause == 8` → `epc += 4` → `syscall()`.
4. `syscall()` (`kernel/syscall.c:137`): `num = trapframe->a7`,
   `trapframe->a0 = syscalls[num]()`. The table maps a number to a function.
5. `sys_sigalarm()` reads arguments with `argint(0)`, `argaddr(1)`, which read
   `trapframe->a0`, `trapframe->a1`.
6. Return value goes to `trapframe->a0` → back to the user in register `a0`.

### 2.8 RISC-V registers (calling convention)
| Register | Role | Saved by |
|---|---|---|
| `ra` | return address | caller |
| `sp` | stack pointer | callee |
| `a0–a7` | arguments, `a0` = return value, `a7` = syscall number | caller |
| `t0–t6` | temporaries | caller |
| `s0–s11` | saved registers | callee |
| `gp`, `tp` | global / thread pointer | — |

**Why save ALL registers, not only the callee-saved ones?** A normal function
call happens at a place the compiler chose, so the compiler saves what it needs
first. An interrupt can happen **between any two instructions**. The program
did not prepare for it, so even `t0` and `a0` may hold live values. So we save
everything (test1 and test3 show this).

---

## Part 3. What we did — every change, line by line

Diff summary: `kernel/` proc.h, proc.c, exec.c, trap.c, syscall.h, syscall.c,
sysproc.c; `user/` user.h, usys.pl, alarmtest.c (new), alarmdemo.c (new);
Makefile; CI files.

### 3.1 `kernel/syscall.h:24-25` — numbers
```c
#define SYS_sigalarm  23
#define SYS_sigreturn 24
```
The next free numbers after `SYS_sync 22`. (clang-format aligned the old lines,
that's why the diff touches the whole file.)

### 3.2 `kernel/syscall.c:106-107, 135-136` — the table
```c
extern uint64 sys_sigalarm(void);
extern uint64 sys_sigreturn(void);
...
  [SYS_sigalarm]  = sys_sigalarm,
  [SYS_sigreturn] = sys_sigreturn,
```
`extern` = "this function exists in another file (sysproc.c)". The
`[N] = f` syntax puts `f` at index `N` of the array.

### 3.3 `user/usys.pl:46-47`, `user/user.h:28-29` — user side
```perl
entry("sigalarm");
entry("sigreturn");
```
```c
int sigalarm(int ticks, void (*handler)());
int sigreturn(void);
```
`void (*handler)()` = "a pointer to a function with no arguments that returns
nothing". In machine code it is just an address.

### 3.4 `kernel/proc.h:105-110` — new state of a process
```c
int alarm_interval;        // fire every alarm_interval ticks; 0 = off
uint64 alarm_handler;      // user address of the handler function
int alarm_ticks;           // ticks passed since the last fire
int alarm_inhandler;       // 1 while the handler runs (no re-entry)
struct trapframe alarm_tf; // user registers saved before the handler
```
- `alarm_handler` is `uint64`, not a function pointer: it is a **user**
  address, so the kernel must never call it, only put it in `epc`.
- `alarm_tf` is a full copy (288 bytes) **inside** `struct proc`. Simple: no
  extra `kalloc()`/`kfree()` and nothing to forget to free.

### 3.5 `kernel/proc.c:149-153` (in `allocproc`) and `kernel/exec.c:140-144`
```c
p->alarm_interval = 0;
p->alarm_handler = 0;
p->alarm_ticks = 0;
p->alarm_inhandler = 0;
```
- `allocproc()` is used for every new process (also by `fork`). The `proc`
  array is reused, so old values from a dead process could stay. We clear them.
- `kfork()` copies the trapframe but **not** these fields, so the child has no alarm.
- In `kexec()` we clear them **after** the new image is committed: the old
  handler address points into old code, which no longer exists.

### 3.6 `kernel/sysproc.c:117-132` — `sys_sigalarm`
```c
uint64
sys_sigalarm(void)
{
  int interval;
  uint64 handler;
  struct proc *p = myproc();      // the process that made the call

  argint(0, &interval);           // 1st arg = trapframe->a0
  argaddr(1, &handler);           // 2nd arg = trapframe->a1
  if (interval < 0)
    return -1;                    // bad argument

  p->alarm_interval = interval;   // 0 means "off"
  p->alarm_handler = handler;
  p->alarm_ticks = 0;             // start counting from now
  return 0;
}
```
- We don't check `handler`. It's just a number for us. If it's bad, the
  **user** program crashes later (page fault in user mode → only this process is
  killed). The kernel never reads memory at that address.
- `handler == 0` is **valid**! In `alarmdemo`, `handler` is at address `0x0`
  (gdb shows it). That's why "on/off" is decided by `interval > 0`, not by `handler != 0`.

### 3.7 `kernel/trap.c:84-95` — the heart: counting and starting the handler
```c
  // alarm: count timer ticks this process spent in user mode.
  if (which_dev == 2 && p->alarm_interval > 0) {   // timer + alarm is on
    p->alarm_ticks++;                              // one more tick
    if (p->alarm_ticks >= p->alarm_interval && !p->alarm_inhandler) {
      p->alarm_ticks = 0;                          // start a new period
      p->alarm_inhandler = 1;                      // block re-entry
      // save every user register, so sigreturn can resume the program.
      p->alarm_tf = *p->trapframe;                 // copy 288 bytes
      // return to user space at the handler instead of the old pc.
      p->trapframe->epc = p->alarm_handler;
    }
  }
```
Line by line:
- `which_dev == 2`: this trap was a **timer** interrupt (`devintr()` returns 2).
- Code is in `usertrap()`, so the tick arrived **while the process was in user
  mode**. Ticks in the kernel go to `kerneltrap()` and are not counted.
- `>=` and not `==`: ticks keep growing while the handler runs (the flag blocks
  delivery). With `==` we could skip past N and never fire again.
- `alarm_ticks = 0` resets the period, so the handler is called **periodically**.
- `alarm_inhandler = 1`: until `sigreturn`, no new handler.
- `p->alarm_tf = *p->trapframe;` = struct copy (C copies all fields). This is
  "a photo" of the program state at the interrupt, including `epc` = the
  interrupted instruction.
- `p->trapframe->epc = p->alarm_handler;` → `prepare_return()` writes it into
  `sepc`, and `sret` jumps to the handler. **All other registers stay as they
  were**, including `sp` → the handler uses the same user stack below the
  current `sp`.
- The placement: **after** `if (killed(p)) kexit(-1);` (don't bother if the
  process is dying) and **before** `yield()` and `prepare_return()` (the
  trapframe must be ready before we go back).

### 3.8 `kernel/sysproc.c:137-149` — `sys_sigreturn`
```c
uint64
sys_sigreturn(void)
{
  struct proc *p = myproc();

  if (!p->alarm_inhandler)       // not inside a handler: nothing to restore
    return -1;

  *p->trapframe = p->alarm_tf;   // put the photo back (all regs + epc)
  p->alarm_inhandler = 0;        // allow the next alarm
  return p->trapframe->a0;       // = the saved a0 (see below)
}
```
The tricky part (explain it slowly):
- `sigreturn` is itself a system call. In `usertrap`, `epc += 4` was done on
  **the current trapframe** (the `ecall` inside the handler). Then we overwrite
  the whole trapframe with `alarm_tf`, so `epc` becomes the **interrupted
  instruction** (not +4). That's correct: that instruction was never executed.
- After we return, `syscall()` does `trapframe->a0 = <our return value>`. If we
  returned `0`, the interrupted code would suddenly see `a0 = 0`. Returning the
  saved `a0` writes the same value back, so nothing changes. test3 checks this.
- The kernel fields (`kernel_sp`, `kernel_satp`…) are also restored from the
  photo, but that's harmless: `prepare_return()` writes them again before every
  return to user mode.

### 3.9 Makefile:170-171
`$U/_alarmtest\` and `$U/_alarmdemo\` in `UPROGS` → compiled and put into `fs.img`.

### 3.10 `user/alarmdemo.c` (for the live demo)
Main loop prints `.` every 10,000,000 iterations. The handler prints `alarm! N`
and calls `sigreturn()`. Stops after 5 alarms. `alarmdemo 20` = every 20 ticks.

---

## Part 4. One alarm, with real numbers (from our gdb session)

`alarmdemo`, interval 5. Addresses come from `user/alarmdemo.asm`:
- `handler` is at `0x0`
- main loop instruction at `0xbc`: `mul a5,s1,s3` (the `i % 10000000` check)
- `sigreturn` stub: `ecall` at `0x47a`, `ret` at `0x47e`

```
1. main runs the loop, pc = 0xbc. 5th timer tick arrives in user mode.
2. uservec saves regs to trapframe; usertrap: trapframe->epc = 0xbc.
3. our code: alarm_tf = *trapframe (epc 0xbc, a0 = 1, s1 = 154323634 (= i), ...)
             trapframe->epc = 0x0
4. sret -> pc = 0x0 = handler(). It prints "alarm! 1", calls sigreturn().
5. ecall at 0x47a -> usertrap: epc = 0x47a + 4 = 0x47e -> sys_sigreturn.
   gdb at the start of sys_sigreturn:
     myproc()->alarm_inhandler = 1
     myproc()->alarm_handler   = 0x0
     myproc()->alarm_tf.epc    = 0xbc
     myproc()->trapframe->epc  = 0x47e
6. *trapframe = alarm_tf  -> epc = 0xbc again; return a0 = 1 (value returned is 1)
7. after it: myproc()->trapframe->epc = 0xbc, alarm_inhandler = 0
8. sret -> main continues at 0xbc with the same registers.
```

---

## Part 5. Design decisions — "why did you do it this way?"

| Decision | Why | Alternative |
|---|---|---|
| Save the whole trapframe | interrupt can come anywhere, all regs may be live | save only some regs → test1/test3 fail |
| Store the copy in `struct proc` | simple, no allocation/free, user can't modify it | `kalloc` a page (MIT solution often does) → must free in `freeproc`; or push on the user stack like Linux → user could tamper with it |
| Count ticks in `usertrap` only | "CPU time the process uses" in user mode; we can only redirect at return to user anyway | count in `clockintr` for the running process |
| `inhandler` flag | otherwise a second alarm overwrites `alarm_tf` → original state lost forever | queue/nesting: need a stack of saved frames |
| `>=` instead of `==` | ticks continue during handler; avoid "missing" the moment | — |
| `interval > 0` as "on" | handler at address 0 is legal | `handler != 0` → breaks alarmdemo/alarmtest |
| return saved `a0` | `syscall()` overwrites `a0` | special-case `sigreturn` in `syscall()` |
| no lock | alarm fields are used only by the process itself (its syscalls and its own `usertrap`); a process runs on one CPU at a time | a lock would be needed if another process/CPU changed them (like `kill`) |
| reset in fork/exec | Linux semantics; address invalid after exec | inherit in fork (also possible, Linux doesn't) |

---

## Part 6. Limitations (say them honestly if asked — it shows understanding)

1. **It does NOT wake a process blocked in `read()`.** The course intro talks
   about timeouts for blocking calls. Our alarm counts only ticks spent in user
   mode, and a sleeping process gets none. To support it you'd need: count
   **wall-clock** ticks in `clockintr()` for every process with an alarm; when
   it expires, set a "pending" flag and `wakeup()` the process; make `read` check
   the flag (like it checks `killed(p)`) and return -1 (in Linux: `EINTR`).
2. **Precision = 1 tick (~0.1 s)**, and the handler runs only when the
   process is scheduled. If the process waits for the CPU, the handler is late.
3. **Missed alarms are not queued.** If the handler is slower than the interval,
   several periods become one alarm (like ordinary Linux signals).
4. **The handler must call `sigreturn()`.** If it just returns, `ret` uses
   `ra` = the `ra` of the interrupted code → jumps to a random place. Linux
   fixes this by putting the address of a small `sigreturn` trampoline into `ra`
   (`sa_restorer` / vDSO).
5. **Only one level** (no nested handlers), only one kind of signal.
6. Our alarm ≈ Linux `setitimer(ITIMER_VIRTUAL)` (user CPU time, `SIGVTALRM`),
   **not** `alarm()` (`ITIMER_REAL`, wall-clock time, `SIGALRM`).

---

## Part 7. The tests (`user/alarmtest.c`)

| Test | Lines | How it works | Which bug it catches |
|---|---|---|---|
| test0 | 28-42 | `sigalarm(2, periodic)`, wait up to ~10 s (100 ticks) for `count > 0` | handler never called (no tick counting / no `epc` change) |
| test1 | 46-69 | loop until 10 alarms; `a += i`, `b += 3*i` live in registers; at the end check `a == i*(i-1)/2` and `b == 3*a` | registers not restored; alarm not periodic |
| test2 | 71-100 | interval 1, handler spins 5 ticks; `depth` counts active handlers; `depth > 1` → bad | no re-entry protection |
| test3 | 102-132 | inline asm: `li a0, 0xac`, loop in registers until `fired`, then read `a0` | `sigreturn` returns 0 → `a0` broken |
| test4 | 134-148 | set then cancel; spin 10 ticks; handler must not run | `sigalarm(0,0)` doesn't stop it |
| test5 | 150-170 | parent sets alarm, forks; child spins 10 ticks and exits with 1 if it got an alarm | alarm inherited in fork |

Details he might ask:
- **Why `volatile`?** `count` is changed by the handler, which the compiler
  can't see being called from the loop. Without `volatile`, the compiler may
  read `count` once into a register and loop forever.
- **Why does test3 use asm?** In C I can't control which register a value is in.
  In asm I put `0xac` into `a0` myself and the loop never writes to `a0`.
  `"a0", "t0", "memory"` in the clobber list tells the compiler we use them.
- **Why `count = 0` in the test5 child?** The parent may get an alarm between
  `sigalarm` and `fork`, and `count` (a variable in memory) is copied into the
  child. We want to count only alarms **in the child**.
- **How do I know the tests are real?** I broke the kernel on purpose: removed
  the `!p->alarm_inhandler` check → test2 failed; made `sigreturn` return 0 →
  test3 failed with `a0 = 0x0`. Then restored → all pass.

Output (real run):
```
$ alarmtest
test0 start
test0 passed (1 alarms)
test1 start
test1 passed (10 alarms)
test2 start
test2 passed (2 alarms)
test3 start
test3 passed
test4 start
test4 passed
test5 start
test5 passed
alarmtest finished
```

---

## Part 8. The demo — exact steps

### 8.1 Before the defense (in the Ubuntu VM)
```bash
git clone <your private repo> && cd xv6-riscv
git checkout lab-alarm
make clean && make qemu          # must boot to "$ "
```
Toolchain if missing: `sudo apt install git build-essential gdb-multiarch qemu-system-misc gcc-riscv64-linux-gnu binutils-riscv64-linux-gnu`.

### 8.2 Demo 1 — it works (1 minute)
```
$ alarmdemo          # alarms every 5 ticks: dots, "alarm! 1" ... "alarm! 5"
$ alarmdemo 20       # every 20 ticks: ~4x more dots between alarms
$ alarmtest          # all 6 "passed"
```
What to say: "More ticks between alarms → the main loop runs longer → more dots.
After every `alarm!` the dots continue — that's the program resuming after `sigreturn`."

### 8.3 Demo 2 — automatic tests (what CI runs)
```bash
sh ./ci/test/run.sh alarmtest     # → "Suite 'alarmtest' is done!"
./test-xv6.py -q usertests        # → ALL TESTS PASSED (nothing broken)
```
(Full `./test-xv6.py usertests` is long; on a slow machine it can time out —
it timed out on the unchanged course code too on my Mac.)

### 8.4 Demo 3 — gdb: show the saved registers (strong "I understand" demo)
Terminal 1:
```bash
make CPUS=1 qemu-gdb
```
Terminal 2:
```bash
gdb-multiarch -x .gdbinit        # (if it refuses .gdbinit: add "set auto-load safe-path /" to ~/.config/gdb/gdbinit)
(gdb) break sys_sigreturn
(gdb) continue
```
In xv6 (terminal 1) type `alarmdemo`. gdb stops. Then:
```
(gdb) print myproc()->alarm_inhandler      # 1
(gdb) print/x myproc()->alarm_handler      # 0x0   (handler is at address 0!)
(gdb) print/x myproc()->alarm_tf.epc       # 0xbc  (where main was interrupted)
(gdb) print/x myproc()->trapframe->epc     # 0x47e (after ecall in sigreturn stub)
(gdb) print myproc()->alarm_tf             # all saved registers
(gdb) finish
(gdb) print/x myproc()->trapframe->epc     # 0xbc  -> back to main
(gdb) print myproc()->alarm_inhandler      # 0
```
Then show `user/alarmdemo.asm`: `0:` is `handler`, `bc:` is in `main`'s loop,
`47a: ecall` / `47e: ret` is the `sigreturn` stub.
(Use `myproc()`: `p` is "optimized out" at the start of the function.)
Exit gdb: `quit`. Exit QEMU: `Ctrl-A`, then `X`.

Other useful breakpoints: `break trap.c:91` (the moment we save the photo),
then `print/x p->trapframe->epc` before and after `next`.

### 8.5 Demo 4 — "what if you remove X?" (if he asks)
- Remove `&& !p->alarm_inhandler` → `make qemu` → `alarmtest` → `test2 failed: handler re-entered`.
- Make `sys_sigreturn` `return 0;` → `test3 failed: a0 = 0x0, want 0xac`.
- Don't save `alarm_tf` / don't restore → program jumps to the wrong place → crash (`usertrap(): unexpected scause`).
Remember to undo the change (`git checkout kernel/`).

---

## Part 9. Question bank

### 9.1 Official questions for XV6-21 (from the doc)

**Q1. How can the OS call a user handler after an interval? What role do timer interrupts play?**
EN: The hardware timer gives an interrupt every ~0.1 s. Each time a timer interrupt
arrives while the process is in user mode, `usertrap` increases `alarm_ticks`.
When it reaches the interval, the kernel saves all registers and puts the
handler address into `trapframe->epc`. On return to user mode `sret` jumps
to the handler. Without the timer interrupt the kernel would never get control
from a program that runs a loop without system calls.
RU: Аппаратный таймер генерирует прерывание примерно каждые 0,1 с. В `usertrap` при
таймерном прерывании из user mode увеличивается `alarm_ticks`. При достижении интервала
ядро сохраняет регистры и записывает адрес обработчика в `trapframe->epc`; `sret`
переходит в обработчик. Без таймера ядро не получило бы управление от программы,
крутящей цикл без системных вызовов.

**Q2. Why can't the handler be called like a normal function from anywhere in the kernel? What about the user context?**
EN: (1) The handler is user code at a user virtual address; the kernel runs with the
kernel page table, where this address is not mapped (or is something else).
(2) Running user code in S-mode would give it kernel rights: a security hole.
(3) The handler must run on the **user** stack with the **user** registers, and
the kernel stack is small and used by the kernel. (4) The kernel may hold locks;
user code could block forever. So the kernel only prepares the trapframe and
returns to user mode; the handler runs in U-mode.
RU: Обработчик — код пользователя по пользовательскому адресу; в таблице страниц ядра
его нет. Выполнение пользовательского кода в S-режиме = права ядра (дыра). Обработчик должен
работать на пользовательском стеке и в пользовательском контексте. Поэтому ядро лишь
меняет trapframe и возвращается в U-режим.

**Q3. How must the state be saved and restored? What if not all registers are restored?**
EN: Before jumping I copy the whole trapframe (31 registers + pc) to `p->alarm_tf`;
`sigreturn` copies it back. The interrupt can come between any two instructions,
so any register may hold a live value. If e.g. `t0` is not restored, a
calculation gives a wrong result; if `sp` or `ra` is not restored, the program
crashes. If `a0` is broken by the return value of `sigreturn`, the code sees a
wrong value (my test3).
RU: Копирую весь trapframe (все регистры и pc) в `alarm_tf`, `sigreturn` копирует обратно.
Прерывание может прийти между любыми инструкциями, любой регистр может быть «живым».
Не восстановили `t0` — неверный результат; `sp`/`ra` — падение; `a0` — test3.

**Q4. Hardware timer interrupt vs software signal? Is the signal handled exactly on time?**
EN: An interrupt is a hardware event for the **CPU**: it's handled immediately
(if interrupts are enabled), in the kernel. A signal is a software event for a
**process**: the kernel just notes it and delivers it when this process
returns to user mode. Not exact: (1) resolution is one tick, (2) we count only
user-mode ticks, (3) if the process is sleeping or waiting for the CPU, delivery
waits, (4) if a handler is already running, it waits for `sigreturn`.
RU: Прерывание — аппаратное событие для процессора, обрабатывается сразу в ядре.
Сигнал — программное событие для процесса, доставляется при возврате процесса в
user mode. Не точно: шаг — тик; считаем только тики в user mode; если процесс не
выполняется — ждёт; если обработчик ещё работает — ждёт `sigreturn`.

**Q5. What if the next alarm comes before the previous handler finished? How to make it safe?**
EN: A second delivery would overwrite `alarm_tf` with the handler's state, and the
original program state is lost forever: after two `sigreturn`s we'd come back
into the handler, not to the program. I use the flag `alarm_inhandler`: while it
is 1, delivery is postponed (ticks still counted). Linux does the same: during a
handler, the same signal is blocked (`sa_mask`); signals are not queued, so
several become one. Another option: a stack of saved frames (nesting), like
Linux does when it puts each frame on the user stack.
RU: Повторная доставка перезаписала бы `alarm_tf`, исходное состояние потеряно. Флаг
`alarm_inhandler` откладывает доставку до `sigreturn`. В Linux так же: сигнал блокируется
на время обработчика, несколько сигналов сливаются в один.

### 9.2 Syscall questions (XV6-6) — likely because I added two syscalls

**Why does an OS need system calls? Why can't a program just call a kernel function?**
Isolation. Kernel code and data are in memory the user can't access (no
`PTE_U`), and privileged instructions don't work in U-mode. `ecall` is the only
controlled door: the CPU switches mode and jumps to **one fixed address**
(`stvec`), so the user can't jump into the middle of the kernel. The kernel
then checks the request.
RU: Изоляция. Память ядра недоступна из U-режима, привилегированные инструкции запрещены.
`ecall` — единственная контролируемая точка входа (адрес в `stvec`).

**How does the switch user → kernel work in RISC-V? What happens after `ecall`?**
Hardware: `sepc = pc`, `scause = 8`, `sstatus.SPP = 0` (came from U),
interrupts off, mode = S, `pc = stvec` (= `uservec`). Software: trampoline saves
registers to the trapframe, switches to the kernel page table and stack, calls
`usertrap()`. Back: `prepare_return()` + `userret` + `sret`.

**How does the kernel know which syscall? How are arguments and return value passed?**
Number in `a7`, arguments in `a0–a5`; saved in the trapframe; `syscall()` uses
`a7` as an index into `syscalls[]`; `argint/argaddr/argstr` read `a0–a5`; result
→ `trapframe->a0`.

**Why change several files? What if the syscall is in the kernel but there is no user wrapper?**
Each part has a job: number (`syscall.h`) → table (`syscall.c`) → implementation
(`sysproc.c`) → stub that does `li a7; ecall` (`usys.pl`) → C prototype
(`user.h`). Without the wrapper: C programs get "undefined reference to
`sigalarm`" at link time. The syscall still exists: hand-written asm
`li a7, 23; ecall` would work. Without the prototype: compiler error (implicit declaration, `-Werror`).

**Why can't the kernel use a user pointer without checks? Role of virtual memory?**
A user pointer is a virtual address in **the user's** page table. The kernel
runs with its own page table, so the same number means something else (maybe
kernel memory!). Also the user could pass a kernel address to make the kernel
read/write secrets. So xv6 uses `copyin/copyout`, which walk the **user** page
table, check `PTE_U` and the size. In my lab: the handler pointer is never
dereferenced by the kernel, only put into `epc`, so no check is needed: a
bad address only crashes the user program.

**What is ABI vs API?**
API = source-level interface: `int sigalarm(int, void(*)())` in `user.h`.
ABI = binary-level rules: which register holds which argument (`a0..a5`),
syscall number in `a7`, return in `a0`, `ecall` instruction, struct layout,
calling convention (caller/callee-saved). If the ABI changes, old binaries break,
even if the source is the same.

**How can you study what the OS does during a syscall? Breakpoints vs tracing?**
gdb (`make qemu-gdb`, `break sys_sigreturn`, `print`, `finish`): stops at one
moment and lets you look at all state. Tracing (printk / `strace` in Linux /
perf): records a sequence of events over time without stopping, shows order and
frequency but less detail. (I can show the gdb demo from 8.4.)

**How does xv6 boot (QEMU → user space)?**
1. QEMU `-bios none -kernel kernel/kernel` loads the kernel at `0x80000000`;
   every hart jumps there.
2. `entry.S _entry`: set stack `sp = stack0 + (hartid+1)*4096`, call `start()`.
3. `start.c start()` (M-mode): `mstatus.MPP = S`, `mepc = main`, `satp = 0`,
   delegate all traps to S (`medeleg/mideleg`), PMP, `timerinit()` (enable
   `stimecmp`), `tp = hartid`, `mret` → `main()` in S-mode.
4. `main.c main()` on hart 0: console, `kinit` (page allocator), `kvminit` +
   `kvminithart` (paging on), `procinit`, `trapinit/trapinithart`, PLIC, buffer
   cache, inodes, files, virtio disk, `userinit()` (first process). Other harts
   wait for `started`, then turn on paging and traps.
5. `scheduler()` runs the first process → `forkret()` → `fsinit()`, `kexec("/init")`
   → return to user mode → `init` opens the console and starts `sh`.

**How is the kernel's code address set?**
`kernel/kernel.ld`: `. = 0x80000000;` and `entry.o(_entry)` first. QEMU's `virt`
machine has RAM starting at `0x80000000` and jumps there.

**How to see the kernel code while it runs?**
`kernel/kernel.asm` (objdump with source); gdb `x/10i $pc`, `layout asm`,
`info registers`; `print` variables.

### 9.3 More "understanding" questions (be ready)

- **What is `epc` and why does changing it redirect the program?**
  `prepare_return` copies `trapframe->epc` to `sepc`; `sret` jumps to `sepc`.
- **Why is the handler not called in `kerneltrap()`?** Timer ticks while the
  CPU runs kernel code; we can only start a user function when returning to user mode.
- **What does `yield()` do after the timer?** Gives the CPU to another
  RUNNABLE process (round robin). Our trapframe is already set, so when the
  process runs again, it goes straight into the handler.
- **Can the handler use the stack? Doesn't it destroy the program's stack?**
  It uses memory **below** the current `sp`. RISC-V ABI has no "red zone"
  (nobody stores data below `sp`), so this is safe. (x86-64 Linux has a 128-byte
  red zone, so the kernel skips it.)
- **What happens if the process is killed during the handler?** `kill` sets
  `p->killed`; at the next trap `usertrap` calls `kexit`; the process exits.
  Nothing to clean: `alarm_tf` is part of `struct proc`.
- **Do you need locks?** No: only the process itself reads/writes these fields
  (its syscalls and its own traps run in its own kernel thread, on one CPU at a
  time). `kill` is different: another process changes `p->killed`, so it uses `p->lock`.
- **Multiple CPUs: does each CPU's timer count?** Yes, each hart has its own
  timer. A process runs on one hart at a time; the tick of the hart it's running
  on is counted.
- **What if the handler calls `sigalarm` itself?** It changes the interval and
  resets the counter; `inhandler` stays 1, so the next alarm comes after `sigreturn`.
- **What if the handler calls `exec`?** Alarm is reset in `kexec`; the new
  program starts clean; `alarm_tf` is not used anymore.
- **What if a program calls `sigreturn()` without an alarm?** Returns -1, nothing changes.
- **What if the interval is 1?** The handler is called every tick; if it runs
  longer than 1 tick, the next call happens right after `sigreturn`.
- **Why the size 288 bytes?** 36 fields × 8 bytes. `struct proc` grew by ~300 bytes × 64 processes ≈ 19 KB.
- **How is it similar to Linux?** Linux: `setitimer`/`alarm` → signal pending →
  on return to user mode the kernel builds a signal frame (`ucontext`, saved
  registers) **on the user stack**, sets `pc = handler`, `ra = sigreturn
  trampoline`; `rt_sigreturn` reads the frame and restores the registers. Ours keeps
  the frame in the kernel (safer against tampering, but no nesting).
- **What is SROP?** Sigreturn-oriented programming: an attacker builds a fake
  signal frame on the stack and calls `sigreturn` → sets all registers. Not
  possible in our design since the frame is in kernel memory.
- **Why would `read` with timeout need more than this?** See Limitations #1.

### 9.4 Micro-questions about MY code (uВопросы) — rapid fire
| Question | Answer |
|---|---|
| Number of your syscalls? | 23 and 24 (`syscall.h:24-25`) |
| Where is `a7` read? | `syscall.c` in `syscall()`: `num = p->trapframe->a7` |
| How do you read the handler argument? | `argaddr(1, &handler)` → `trapframe->a1` |
| Why `argaddr` and not `argint` for handler? | it's a 64-bit address; `argint` gives 32 bits |
| What does `which_dev == 2` mean? | timer interrupt (`devintr` returns 2) |
| Where do you reset the counter? | `trap.c:88` (on fire) and `sysproc.c:130` (on `sigalarm`) |
| What does line `trap.c:91` copy? | whole `struct trapframe` (288 B) into `p->alarm_tf` |
| Why is the alarm code before `yield()`? | trapframe must be ready before we may switch away and later return |
| Why after `killed(p)`? | a dying process doesn't need a handler |
| What does `sigreturn` return? | the saved `a0`; -1 if not in a handler |
| Why not return 0? | `syscall()` writes it into `a0` → breaks the interrupted code (test3) |
| `epc` after `sigreturn` = ? | the interrupted instruction, not +4 (the +4 was on the replaced trapframe) |
| Where do you clear fields for a new process? | `allocproc`, `proc.c:149-153` |
| Is the alarm inherited by fork? | no (test5) |
| After exec? | turned off, `exec.c:140-144` |
| What is `alarm_inhandler` for? | block re-entry (test2) |
| Why `>=` not `==`? | ticks may pass the interval while blocked |
| Why `interval > 0` and not `handler != 0`? | handler at address 0 is valid (alarmdemo's handler is at 0x0) |
| Where is the handler in alarmdemo? | `0x0`, see `user/alarmdemo.asm` |
| What does `alarmtest` test2 measure? | `depth` > 1 means handler re-entered |
| Why `volatile`? | variable changed by the handler; compiler must re-read it |
| How did you add the program to xv6? | `UPROGS` in Makefile → `mkfs` puts `_alarmtest` into `fs.img` |
| What does `usys.pl` generate? | `usys.S` with `li a7, SYS_x; ecall; ret` per syscall |
| Where is the user's `sp` during the handler? | the same as at the interrupt; handler's frame goes below it |
| How long is a tick? | 1,000,000 timer cycles at 10 MHz = 0.1 s (`clockintr`) |
| Where is the trapframe in user memory? | `TRAPFRAME = TRAMPOLINE - PGSIZE`, mapped without `PTE_U` |
| What is the trampoline? | one page with `uservec/userret`, mapped at the same address in kernel and user page tables, so code keeps working when `satp` changes |

### 9.5 Linux comparison (if he goes deeper)
- `alarm(sec)` → `SIGALRM` after wall-clock time (ITIMER_REAL).
- `setitimer(ITIMER_VIRTUAL)` → `SIGVTALRM` after **user CPU time** — this is what our `sigalarm` is like.
- `setitimer(ITIMER_PROF)` → user + kernel CPU time (profilers).
- `sigaction(SIGALRM, &sa, 0)` registers the handler; `sa_mask` = what is blocked during it; `SA_RESTART` = restart interrupted syscalls instead of `EINTR`.
- Default action of `SIGALRM` = terminate the process.
- Lab 2 connection: in my shell I used `sigaction` for `SIGINT` from the user side — now I implemented the kernel side.

---

## Part 10. Small programs he may ask you to write

**A. Print a message every 10 ticks, 3 times.**
```c
#include "kernel/types.h"
#include "user/user.h"

volatile int n;

void
h()
{
  n++;
  printf("tick %d\n", n);
  sigreturn();
}

int
main()
{
  sigalarm(10, h);
  while (n < 3)
    ;
  sigalarm(0, 0);
  exit(0);
}
```
Add `$U/_name\` to `UPROGS`, `make qemu`.

**B. Watchdog: stop a loop that takes too long.**
```c
volatile int timeout;
void h() { timeout = 1; sigreturn(); }
int main() {
  sigalarm(30, h);                // ~3 seconds of CPU time
  long i = 0;
  while (!timeout) i++;           // "work" that never ends
  sigalarm(0, 0);
  printf("stopped after %ld iterations\n", i);
  exit(0);
}
```

**C. Show that it's per-process CPU time:** run `alarmdemo &; alarmdemo` (two
copies). Each gets fewer ticks per second (they share the CPU), so alarms come
less often in real time.

---

## Part 11. Cheat sheet (numbers to remember)
| Thing | Value |
|---|---|
| syscall numbers | `SYS_sigalarm 23`, `SYS_sigreturn 24` |
| syscall trap cause | `scause = 8` |
| timer interrupt cause | `0x8000000000000005`, `devintr()` → 2 |
| tick | 1,000,000 cycles @ 10 MHz ≈ 0.1 s |
| trapframe | 288 bytes = 36 × 8 |
| kernel start | `0x80000000` (`kernel.ld`) |
| files changed | trap.c, sysproc.c, proc.h, proc.c, exec.c, syscall.h/.c, user.h, usys.pl, Makefile |
| key lines | `trap.c:84-95`, `sysproc.c:114-149`, `proc.h:105-110` |

## Part 12. What's left
- Teacher approval of the variant (context file says "write here").
- Commit on `lab-alarm`, push to the private repo, PR into `main`, CI green.
- Report (EN + RU, Typst → PDF).
