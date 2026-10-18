#!/usr/bin/env bash
# Usage: ./snapshot.sh <label>   -> logs/snapshot_<label>.txt
set -euo pipefail
cd "$(dirname "$0")"
{
  date; uptime
  free -h
  top -bn1 | head -15
  fincore graphs/*.bin
  sysctl vm.dirty_ratio vm.dirty_background_ratio vm.dirty_expire_centisecs kernel.perf_event_paranoid
} > "logs/snapshot_$1.txt" 2>&1
echo "saved logs/snapshot_$1.txt"
