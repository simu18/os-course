#!/usr/bin/env bash
# Variant: Write, Cache, 10M vs 1M, Rand -> two random-order graphs, same seed.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p graphs
for size in 1M 10M; do
  python3 ../util/graphgen.py -s "$size" --seed 427 --topology chain \
    -b 0.5 --min-step-pages 2 --verify \
    -o "graphs/graph-rand-$size.bin" > "graphs/graph-rand-$size.log"
  grep -E "число вершин|root_index" "graphs/graph-rand-$size.log"
done
sha256sum graphs/*.bin
