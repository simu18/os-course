#!/usr/bin/env bash
# System passport (README 4.1) -> logs/passport.txt
set -uo pipefail
cd "$(dirname "$0")"
OUT=logs/passport.txt
{
for cmd in "date" "systemd-detect-virt" "uname -a" "cat /etc/os-release" "nproc" \
           "lscpu" "lscpu -e" "numactl --hardware" "free -h" "getconf PAGESIZE" \
           "lsblk -d -o NAME,ROTA,SIZE,MODEL,TRAN" "cat /sys/block/vda/queue/rotational" \
           "cat /sys/block/vda/queue/scheduler" "df -hT ." \
           "ls /sys/devices/system/cpu/cpu0/cpufreq" \
           "sudo lshw -short -class processor -class memory -class disk" \
           "sudo smartctl -a /dev/vda" \
           "sysctl vm.dirty_ratio vm.dirty_background_ratio vm.dirty_expire_centisecs vm.swappiness kernel.perf_event_paranoid" \
           "clang --version" "python3 --version"; do
  echo "===== \$ $cmd"
  eval "$cmd" 2>&1
  echo
done
} > "$OUT"
echo "saved $OUT"
