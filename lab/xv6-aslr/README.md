# XV6-17 «ASLR» (Lab 4)

Address space layout randomization for xv6-riscv user programs. On every
`exec()` the program's code and data go to a random page (never page 0,
so null pointers fault), and there are random gaps before the stack and
between the stack and the heap.

| Path | What |
|---|---|
| `xv6-riscv/` | full xv6-riscv source (based on `secs-dev/xv6-riscv` main `3a72ffb`) with ASLR |
| `aslr.patch` | only the changes against upstream (`git apply aslr.patch` in a clean xv6-riscv) |
| `report/` | report PDFs (EN, RU) and their Typst sources |
| `ASLR_defense_notes.md` | defense preparation notes |

How: user programs are linked at 0 with `--emit-relocs`; the build tool
`mkfs/relocs.c` keeps only the absolute pointers (`R_RISCV_64`) and marks
the file `ET_DYN`; `exec()` loads it at a random base and adds the base to
each pointer (`kernel/exec.c`). `setaslr(0)` / `norand prog` turns it off.

## Run

```sh
cd xv6-riscv
make qemu      # then in xv6: aslrdemo (run it a few times), norand aslrdemo, aslrtest
sh ./ci/test/run.sh aslrtest
```
