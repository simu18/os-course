# Lab 1 (EXP-0) — Notes

## Environment
- VM: UTM on Mac, Ubuntu, arch = aarch64, kernel 7.0.0-34-generic
- Virtualization: qemu (confirmed via systemd-detect-virt)
- Kernel page size: getconf PAGE_SIZE = 4096 (matches graphgen's internal page_size=4096)
- clang: Ubuntu clang 21.1.8 (6ubuntu1), target aarch64-unknown-linux-gnu
- gcc: 15.2.0 (Ubuntu 15.2.0-16ubuntu1)
- python3: 3.14.4
- Root fs: /dev/vda2, ext4, 24G total (confirmed via df -TH — NOT tmpfs)
- RAM: 3.3Gi total; already 309Mi in swap at idle with only ~589Mi free —
  risk of swap noise during final series; plan to bump VM RAM in UTM before Step 10
- Host (source: macOS "About This Mac"): <FILL IN chip, RAM, Mac model>

## CPU (guest, via lscpu)
- Vendor ID: Apple; Model name not exposed by hypervisor ("-")
- 4 cores, 1 thread/core, no SMT, single NUMA node, single socket
- Cache sizes: NOT available (lscpu -e shows 0:0:0 for L1d/L1i/L2 on all cores;
  /proc/cpuinfo has no cache lines) — documented as unknown, not guessed
- BogoMIPS: 48.00
- cpufreq control: NOT AVAILABLE — "no or unknown cpufreq driver is active on this
  CPU" (cpupower), no /sys/devices/system/cpu/cpu*/cpufreq path exists at all.
  Per environment.md guidance: documenting Turbo/governor as uncontrolled in this
  VM rather than forcing a workaround.

## Disk
- Guest sees /dev/vda, virtio, 25-26G, ROTA=1 (reports as rotational/HDD-like)
- FINDING: this is a virtio-blk default, NOT a real disk property — the actual
  host disk is the Mac's SSD. Any disk-type-dependent conclusion in the report
  will cite the host SSD, not this guest flag.
- smartctl /dev/sda failed (wrong device name); retried on /dev/vda: <FILL IN result>
- lshw confirms: vda shown only as "26GB Virtual I/O device", no real model exposed

## Graphs
- Commands used:
  - rand: python3 ../util/graphgen.py -s 64M --seed 427 -o graph-rand.bin
  - seq:  python3 ../util/graphgen.py -s 64M --seed 427 --topology chain -b 0.7 --min-step-pages 2 -o graph-seq.bin
- Seed: 427 for both (per README; repo's cheat-sheet uses different seeds 427/42, not followed)
- node_count=2796201, record_size=24 bytes, min_step_nodes=342 (~8208 bytes)
- forward/backward ratio: rand=0.499/0.501 (requested 0.5), seq=0.304/0.696 (requested 0.7)
- md5: graph-rand.bin=f5d69df9..., graph-seq.bin=5d3f2ba4... (confirmed different)
- Reproducibility confirmed: regenerated graph-rand with same seed -> identical md5
- pathstats.py results:
  - rand: median hop 2055 pages, 93.9% of hops land >64 pages away, 0.0% same-page
  - seq:  median hop 1186 pages, 85.6% of hops land >64 pages away, 0.5% same-page
  - FINDING: despite the name, "seq" graph is not actually sequential/local —
    most hops still jump far. Expect read-vs-mmap gap to dominate over seq-vs-rand gap.

## Build
- Compilers: clang (Ubuntu clang 21.1.8) used for both final binaries, -Wall -O2
- Found and fixed: graph_traverse was briefly built with gcc by mistake;
  rebuilt with clang so both binaries use the same compiler
- No compiler warnings observed from -Wall

## Smoke tests
- All 4 combinations (graph_traverse / graph_traverse_mmap x rand / seq) ran
  successfully, exit code 0, correct node count (2796201) reported each time

## --no-cache finding (IMPORTANT — affects final methodology)
- graph_traverse --no-cache 1 graph-rand.bin: real=3m17.5s (repeated: 3m15.9s),
  user~3.3s, sys~33s -> ~160s is pure I/O wait, invisible in user/sys
- Same command WITHOUT --no-cache, right after drop_caches (truly cold): real=1.83s
- Same command again immediately after (cache now warm): real=1.30s
- --no-cache is ~150x slower than drop_caches-cold. Consistent with O_DIRECT forcing
  fully uncached, readahead-less per-node disk I/O (2.8M tiny I/Os).
- graph_traverse_mmap --no-cache 1 graph-rand.bin (after drop_caches): real=0.385s —
  barely different from a normal mmap run. Confirms mmap's --no-cache (only calls
  madvise, doesn't evict pages) does NOT actually bypass the cache.
- DECISION: using sync + echo 3 > drop_caches as the cold-cache methodology for ALL
  final measurements (both binaries), NOT the --no-cache flag.
- CAVEAT: warm run (1.30s) only ~30% faster than drop_caches-cold run (1.83s) —
  weaker gap than textbook page-cache behavior predicts. Suggests host-level
  (UTM/APFS) disk image caching persists even after guest-side drop_caches.
  Noted as a known VM limitation, not fixable from inside the guest.

## Hypothesis (to finalize before Step 9 pilot)
- Prediction: mmap will be dramatically faster than read/lseek (order of magnitude),
  because read/lseek pays ~2.8M lseek + ~2.8M read syscalls per traversal, while mmap
  pays near-zero per-node syscalls (page faults only).
- Prediction: rand vs seq gap will be small for BOTH binaries, because pathstats shows
  "seq" isn't meaningfully more local than "rand" (median hop 1186 vs 2055 pages).

## TODO next
- Step 6: environment prep (core selection via mpstat, nice, finalize checklist)
- Step 7: baseline measurements (time, /usr/bin/time -v, perf stat, strace, stress-ng)
- Step 9: pilot series, choose N
## Graph fix (post upstream sync)
- OLD graph-seq.bin (--topology chain -b 0.7): median hop 1186 pages, 85.6% hops >64 pages away — NOT sequential, matched course's acknowledged bug
- NEW graph-seq.bin (--topology sequential): median hop 0 pages, 99.4% same-page, 0.6% next-page — true sequential locality
- graph-rand.bin unchanged pattern: median hop 324 pages, 79.9% >64 pages away (node count 436905 at 10M, size changed from 64M to 10M per updated README)
- md5: rand=738ba0d5..., seq=cdef6c51...

## Final results (hires, N=15 collected, after warmup/outlier removal)
- read seq: mean=0.1595s, N=14, CI=[0.1572,0.1617]
- read rand: mean=0.2657s, N=11, CI=[0.2614,0.2700]
- mmap seq: mean=0.0078s, N=13, CI=[0.0071,0.0085]
- mmap rand: mean=0.0194s, N=14, CI=[0.0179,0.0209]
- All 6 pairwise CIs non-overlapping, Welch p << 0.05 for all
- Key findings: (1) true-sequential layout gives 1.67x (read) to 2.5x (mmap) speedup
  from kernel readahead; (2) access method (mmap vs read/lseek) dominates: 8-34x
  faster than locality's 1.7-2.5x effect
- N_for_target (31-39) exceeds actual N (11-14) at 5% target precision — CIs still
  non-overlapping at this N, so conclusions hold; noted as a time-constrained
  pragmatic choice, not oversight
