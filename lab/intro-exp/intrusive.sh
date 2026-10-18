#!/usr/bin/env bash
# Stage 3: does the measuring tool change the measured time? /usr/bin/time vs perf stat.
# Usage: ./intrusive.sh <N> <out.csv>
set -euo pipefail
cd "$(dirname "$0")"
N=$1; OUT=$2; CORE=2
sudo renice -n -5 -p $$ > /dev/null
declare -A CMD=( [read]="./out/graph_traverse --write 5 graphs/graph-rand-10M.bin"
                 [mmap]="./out/graph_traverse_mmap --write 200 graphs/graph-rand-10M.bin" )
echo "program,tool,round,wall_s" > "$OUT"
for round in $(seq 1 "$N"); do
  for prog in read mmap; do
    for tool in $(printf "time\nperf\n" | shuf); do
      t0=$(date +%s%N)
      if [ "$tool" = time ]; then
        /usr/bin/time -o /dev/null taskset -c $CORE ${CMD[$prog]} 2>/dev/null
      else
        perf stat -e task-clock,context-switches,cpu-migrations,page-faults -o /dev/null \
          taskset -c $CORE ${CMD[$prog]} 2>/dev/null
      fi
      t1=$(date +%s%N)
      echo "$prog,$tool,$round,$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.6f", (b - a) / 1e9 }')" >> "$OUT"
    done
  done
  echo "round $round/$N done"
done
