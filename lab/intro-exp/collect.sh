#!/usr/bin/env bash

set -euo pipefail

BIN=${1:?path to traverser}
OUT=${2:?output csv}
MODE=${3:?cold or warm}
shift 3
FLAGS=("$@")                
N=${N:-30}                   # runs per graph; choose it from the pilot series, see analyze.py
ITER=${ITER:-1}              # full traversals per run. ITER=1 keeps "cold" really cold:
                             # with ITER>1 on one file, traversals 2..ITER hit the page cache.
CORE=${CORE:-2}              # logical CPU to pin to; must exist (see `nproc`, `lscpu -e`)
GRAPHS=(graph-seq.bin graph-rand.bin)

case "$MODE" in cold|warm) ;; *) echo "mode must be cold or warm"; exit 1;; esac
[[ -x /usr/bin/time ]] || { echo "GNU time missing: sudo apt install time"; exit 1; }
taskset -c "$CORE" true || { echo "core $CORE does not exist, pick one below $(nproc)"; exit 1; }
SUDO=""; [[ $EUID -ne 0 ]] && SUDO="sudo"

drop_caches() { sync; echo 3 | $SUDO tee /proc/sys/vm/drop_caches > /dev/null; }

echo "timestamp,traverser,graph,mode,flags,iter,core,run_id,wall_s,user_s,sys_s,vol_ctx,invol_ctx,minflt,majflt" > "$OUT"
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT

if [[ $MODE == warm ]]; then           # warm the cache once, then leave it alone
  for g in "${GRAPHS[@]}"; do "$BIN" ${FLAGS[@]+"${FLAGS[@]}"} 1 "$g" 2> /dev/null; done
fi

field() { grep -E "$1" "$tmp" | awk '{print $NF}'; }   # value = last word of the matching line

for i in $(seq 1 "$N"); do
  for g in $(shuf -e "${GRAPHS[@]}"); do
    if [[ $MODE == cold ]]; then drop_caches; fi
    ts=$(date +%s)
    /usr/bin/time -v taskset -c "$CORE" "$BIN" ${FLAGS[@]+"${FLAGS[@]}"} "$ITER" "$g" \
      2> "$tmp" > /dev/null

    wall=$(field 'Elapsed \(wall clock\)' \
           | awk -F: '{ if (NF==3) print $1*3600+$2*60+$3; else print $1*60+$2 }')
    user=$(field '^\s*User time')
    sys=$(field '^\s*System time')
    vol=$(field '^\s*Voluntary context switches')
    inv=$(field '^\s*Involuntary context switches')
    minf=$(field 'Minor \(reclaiming a frame\) page faults')
    majf=$(field 'Major \(requiring I/O\) page faults')

    echo "$ts,$(basename "$BIN"),$g,$MODE,\"${FLAGS[*]:-}\",$ITER,$CORE,$i,$wall,$user,$sys,$vol,$inv,$minf,$majf" >> "$OUT"
  done
  echo "round $i/$N done" >&2
done

