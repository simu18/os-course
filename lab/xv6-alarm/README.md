# XV6-21 «Alarm» (Lab 3)

`sigalarm(n, handler)` / `sigreturn()` system calls for xv6-riscv: the kernel calls
`handler` every `n` timer ticks that the process spends in user mode, and
`sigreturn()` resumes the program exactly where it was interrupted.

| Path | What |
|---|---|
| `xv6-riscv/` | full xv6-riscv source (based on `secs-dev/xv6-riscv` main `3a72ffb`) with the alarm implemented |
| `alarm.patch` | only the changes against upstream (`git apply alarm.patch` in a clean xv6-riscv) |
| `report/` | report in English and Russian (Typst sources + PDF) |
| `ALARM_defense_notes.md` | defense preparation notes |

Changed files: `kernel/proc.h`, `kernel/proc.c`, `kernel/exec.c`, `kernel/trap.c`,
`kernel/sysproc.c`, `kernel/syscall.h`, `kernel/syscall.c`, `user/usys.pl`, `user/user.h`,
`Makefile`, new `user/alarmtest.c` and `user/alarmdemo.c`, CI suite `alarmtest`.

## Run

```sh
cd xv6-riscv
make qemu            # then in the xv6 shell: alarmtest, alarmdemo, alarmdemo 20
sh ./ci/test/run.sh alarmtest
```
