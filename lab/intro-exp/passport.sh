#!/usr/bin/env bash

OUT=${1:?usage: ./passport.sh <output.txt>}
: > "$OUT"

run() {                       # run "$@", log command + output (+ exit status on failure)
  {
    echo
    echo "### $*"
    "$@" 2>&1 || echo "[FAILED: exit code $?]"
  } >> "$OUT"
}
sh_run() {                    # same, for commands that need a shell (pipes)
  {
    echo
    echo "### $1"
    bash -c "$1" 2>&1 || echo "[FAILED: exit code $?]"
  } >> "$OUT"
}

# identity of this snapshot
run date -Is
run uname -a
run systemd-detect-virt              # "none" = bare metal, otherwise the hypervisor name
#cpu
run lscpu
run lscpu -e
sh_run "grep -i cache /proc/cpuinfo | sort -u"
run nproc
sh_run "cpupower frequency-info"
sh_run "cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | sort | uniq -c"
sh_run "cat /sys/devices/system/cpu/intel_pstate/no_turbo"   # 0 = turbo enabled
# memory
run free -h
sh_run "grep -E 'MemTotal|MemAvailable|^Cached|Buffers|SwapTotal' /proc/meminfo"
#disk / filesystem (where the graph files live!)
run lsblk -d -o NAME,MODEL,SIZE,ROTA,TRAN,TYPE
sh_run "cat /sys/block/*/queue/rotational"     # 0 = SSD/NVMe, 1 = HDD (a VM disk may lie)
sh_run "sudo lshw -class disk -class memory -short"
sh_run "sudo smartctl -a /dev/sda"             # change the device; may not work in a VM
run df -Th .                                   # filesystem holding the graphs (NOT tmpfs!)
# load right now
run uptime
sh_run "top -bn1 | head -20"
# toolchain
sh_run "clang --version | head -1"
sh_run "gcc --version | head -1"
sh_run "python3 --version"
sh_run "/usr/bin/time --version"
sh_run "taskset --version"

echo "Wrote $OUT"
