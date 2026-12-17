#!/usr/bin/env bash
# Prints one line: cpu_avg=<pct> power_avg=<n> footprint_mb=<n>
# for the running Mochi process, averaged over [seconds] (default 60).
# Also saves a `sample` of the process and prints its path.
set -euo pipefail

seconds="${1:-60}"
if ! [[ "$seconds" =~ ^[0-9]+$ ]] || [ "$seconds" -lt 5 ]; then
  echo "usage: $0 [seconds>=5]" >&2
  exit 2
fi

pid="$(pgrep -x Mochi | head -1 || true)"
if [ -z "$pid" ]; then
  echo "error: Mochi is not running" >&2
  exit 1
fi

samples=$((seconds / 5 + 1))
top_out="$(top -l "$samples" -s 5 -pid "$pid" -stats cpu,power)"

# Data rows are two numbers; drop the first row (since-launch average).
read -r cpu_avg power_avg < <(
  printf '%s\n' "$top_out" |
    awk 'NF==2 && $1 ~ /^[0-9.]+$/ && $2 ~ /^[0-9.]+$/ { n++; if (n>1) { c+=$1; w+=$2; m++ } }
         END { if (m==0) { print "unknown unknown" } else { printf "%.2f %.1f\n", c/m, w/m } }'
)

if [ "$cpu_avg" = "unknown" ]; then
  echo "cpu_avg=unknown power_avg=unknown"
  echo "error: no top samples parsed" >&2
  exit 3
fi

footprint_mb="$(footprint "$pid" 2>/dev/null | awk '
  /Footprint: [0-9.]+ [KMG]B/ {
    for (i=1;i<=NF;i++) if ($i=="Footprint:") { v=$(i+1); u=$(i+2) }
    if (u ~ /^KB/) v/=1024; else if (u ~ /^GB/) v*=1024
    printf "%.0f\n", v; exit
  }')"
footprint_mb="${footprint_mb:-unknown}"

sample_file="${TMPDIR:-/tmp}/mochi-$(date +%Y%m%d-%H%M%S).sample"
sample "$pid" 5 -file "$sample_file" >/dev/null 2>&1 || true

echo "cpu_avg=${cpu_avg} power_avg=${power_avg} footprint_mb=${footprint_mb}"
echo "sample=${sample_file}"
