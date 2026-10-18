#!/usr/bin/env bash
# Usage: ./collect.sh <graph_traverse|graph_traverse_mmap> <N> <out.csv>
# Variant: Write, Cache (warm), 1M vs 10M, Rand. Equal work per run.
set -euo pipefail
cd "$(dirname "$0")"

PROG=$1; N=$2; OUT=$3
CORE=2
if [ "$PROG" = "graph_traverse" ]; then
  declare -A ITER=( [1M]=50   [10M]=5 )
else
  declare -A ITER=( [1M]=2000 [10M]=200 )
fi
declare -A NODES=( [1M]=43689 [10M]=436905 )

sudo renice -n -5 -p $$ > /dev/null

for s in 1M 10M; do
  taskset -c $CORE ./out/$PROG --write ${ITER[$s]} graphs/graph-rand-$s.bin 2>/dev/null
done

echo "timestamp,program,size,flags,iter,nodes,core,round,pos,wall_s,user_s,sys_s,minflt,majflt,vcs,ics" > "$OUT"
for round in $(seq 1 "$N"); do
  pos=0
  for s in $(printf "1M\n10M\n" | shuf); do
    pos=$((pos + 1))
    t0=$(date +%s%N)
    /usr/bin/time -f "%U,%S,%R,%F,%w,%c" -o /tmp/collect_time.txt \
      taskset -c $CORE ./out/$PROG --write ${ITER[$s]} graphs/graph-rand-$s.bin 2>/dev/null
    t1=$(date +%s%N)
    wall=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.6f", (b - a) / 1e9 }')
    echo "$(date +%s),$PROG,$s,--write,${ITER[$s]},${NODES[$s]},$CORE,$round,$pos,$wall,$(cat /tmp/collect_time.txt)" >> "$OUT"
  done
  echo "round $round/$N done"
done
