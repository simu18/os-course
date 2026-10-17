#!/usr/bin/env bash
# Build both traversal programs exactly as in the README (Step 3).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p out
clang --version | head -1
clang -o out/graph_traverse      src/graph_traverse.c
clang -o out/graph_traverse_mmap src/graph_traverse_mmap.c
echo "built: out/graph_traverse out/graph_traverse_mmap"
