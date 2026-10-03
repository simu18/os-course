# Lab 1 (EXP-0) — Notes

## Environment
- VM: UTM on Mac, Ubuntu, arch = aarch64
- Kernel page size: getconf PAGE_SIZE = 4096 (matches graphgen's internal page_size=4096)
- clang: Ubuntu clang 21.1.8 (6ubuntu1), target aarch64-unknown-linux-gnu
- Root fs: /dev/vda2, ext4, 26G total (confirmed via df -TH — NOT tmpfs)
- RAM: 3.3Gi total, ~350Mi free at idle, 297Mi already in swap (tight — watch for
  swapping if graph size increases later)

## Graphs
- Commands used:
  - rand: python3 ../util/graphgen.py -s 64M --seed 427 -o graph-rand.bin
  - seq:  python3 ../util/graphgen.py -s 64M --seed 427 --topology chain -b 0.7 --min-step-pages 2 -o graph-seq.bin
- Seed: 427 for both (per README; cheat-sheet in repo uses different seeds 427/42, not followed)
- node_count=2796201, record_size=24 bytes, min_step_nodes=342 (~8208 bytes)
- forward/backward ratio: rand=0.499/0.501 (requested 0.5), seq=0.304/0.696 (requested 0.7)
- md5: graph-rand.bin=f5d69df9..., graph-seq.bin=5d3f2ba4... (confirmed different)
- Reproducibility confirmed: regenerated graph-rand with same seed -> identical md5
  (f5d69df9... both times)
- pathstats.py results:
  - rand: median hop 2055 pages, 93.9% of hops land >64 pages away, 0.0% same-page
  - seq:  median hop 1186 pages, 85.6% of hops land >64 pages away, 0.5% same-page
  - FINDING: despite the name, "seq" graph is not actually sequential/local —
    most hops still jump far. Expect read-vs-mmap gap to dominate over seq-vs-rand gap.

## Build
- Compilers: clang (Ubuntu clang 21.1.8) used for both final binaries, -Wall -O2
- Found and fixed: graph_traverse was briefly built with gcc instead of clang by
  mistake; rebuilt with clang so both binaries use the same compiler (final:
  out/graph_traverse 71656 bytes, timestamp 17:18)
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
  final measurements (both binaries), NOT the --no-cache flag. --no-cache is both
  impractical (hours for a full series on the read binary) and, for mmap,
  ineffective anyway.
- CAVEAT: warm run (1.30s) only ~30% faster than drop_caches-cold run (1.83s) —
  weaker gap than textbook page-cache behavior would predict. Suggests host-level
  (UTM/APFS) disk image caching persists even after guest-side drop_caches. Noting
  as a known limitation of the VM setup, not something fixable from inside the guest.

## Hypothesis (to finalize before Step 9 pilot)
- Prediction: mmap will be dramatically faster than read/lseek (order of magnitude),
  because read/lseek pays ~2.8M lseek + ~2.8M read syscalls per traversal, while mmap
  pays near-zero per-node syscalls (page faults only).
- Prediction: rand vs seq gap will be small for BOTH binaries, because pathstats shows
  "seq" isn't meaningfully more local than "rand" (median hop 1186 vs 2055 pages).

## TODO next
- Step 5: system passport (passport.sh)
- Step 6: environment prep (governor, taskset core, nice)
- Step 7: baseline measurements (time, /usr/bin/time -v, perf stat, strace, stress-ng)
