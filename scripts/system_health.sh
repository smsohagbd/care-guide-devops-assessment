#!/usr/bin/env bash
# system_health.sh - production server health check (Step 6).
#
# Collects CPU, memory, disk (all mounted filesystems), load average and
# the top 5 processes by memory. Appends a timestamped entry to a log file
# with basic rotation, prints [WARNING]/[CRITICAL] lines when thresholds
# are exceeded, and returns a monitoring-friendly exit code:
#   0 = healthy, 1 = warning, 2 = critical
set -euo pipefail

CPU_WARN=90
MEM_WARN=85
DISK_WARN=80
LOG_FILE="${HEALTH_LOG_FILE:-health_log.txt}"
LOG_MAX_BYTES="${HEALTH_LOG_MAX_BYTES:-1048576}"   # rotate at 1 MiB
JSON=0

usage() {
  cat <<'EOF'
Usage: system_health.sh [options]

Options:
  --cpu <pct>    CPU usage warning threshold    (default: 90)
  --mem <pct>    Memory usage warning threshold (default: 85)
  --disk <pct>   Disk usage warning threshold   (default: 80)
  --log <file>   Log file to append to          (default: health_log.txt)
  --json         Print the result as JSON
  --help         Show this help

Exit codes: 0 = healthy, 1 = warning, 2 = critical.
Critical is a threshold exceeded by 10 points or more (capped at 98%).
Environment: HEALTH_LOG_FILE, HEALTH_LOG_MAX_BYTES.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cpu)  CPU_WARN="$2"; shift 2 ;;
    --mem)  MEM_WARN="$2"; shift 2 ;;
    --disk) DISK_WARN="$2"; shift 2 ;;
    --log)  LOG_FILE="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

timestamp="$(date '+%Y-%m-%dT%H:%M:%S%z')"
load1="$(awk '{print $1}' /proc/loadavg)"
load5="$(awk '{print $2}' /proc/loadavg)"
load15="$(awk '{print $3}' /proc/loadavg)"

# CPU usage %: sample /proc/stat twice, 0.5s apart (idle+iowait vs total).
read -r _ u1 n1 s1 i1 w1 q1 sq1 _ < /proc/stat
sleep 0.5
read -r _ u2 n2 s2 i2 w2 q2 sq2 _ < /proc/stat
idle_delta=$(( (i2 + w2) - (i1 + w1) ))
total_delta=$(( (u2 + n2 + s2 + i2 + w2 + q2 + sq2) - (u1 + n1 + s1 + i1 + w1 + q1 + sq1) ))
if [[ "$total_delta" -gt 0 ]]; then
  cpu_pct=$(( 100 * (total_delta - idle_delta) / total_delta ))
else
  cpu_pct=0
fi

mem_pct="$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2}
                END {if (t>0) printf "%d", (t-a)*100/t; else print 0}' /proc/meminfo)"

# Disk usage for every real mounted filesystem (skip pseudo filesystems).
disk_lines="$(df -P -x tmpfs -x devtmpfs -x overlay -x squashfs 2>/dev/null \
  | awk 'NR > 1 && $1 ~ /^\// {print}' || true)"
disk_max=0
disk_report=""
while read -r _ _ _ _ use mount; do
  [[ -n "${use:-}" && -d "$mount" ]] || continue
  pct="${use%\%}"
  disk_report+="  ${mount}: ${pct}%"$'\n'
  if [[ "$pct" -gt "$disk_max" ]]; then disk_max="$pct"; fi
done <<< "$disk_lines"

top5="$(ps -eo pid,comm,%mem,%cpu --sort=-%mem 2>/dev/null | head -n 6 || true)"

status=0
warnings=()
check() {  # name value warn_threshold
  local crit=$(( $3 + 10 ))
  if [[ "$crit" -gt 98 ]]; then crit=98; fi
  if [[ "$2" -ge "$crit" ]]; then
    warnings+=("[CRITICAL] $1 usage ${2}% >= ${crit}%")
    status=2
  elif [[ "$2" -ge "$3" ]]; then
    warnings+=("[WARNING] $1 usage ${2}% >= ${3}%")
    if [[ "$status" -lt 1 ]]; then status=1; fi
  fi
}
check "CPU"    "$cpu_pct"  "$CPU_WARN"
check "Memory" "$mem_pct"  "$MEM_WARN"
check "Disk"   "$disk_max" "$DISK_WARN"

# --- log rotation: keep one previous file, never grow without bound ---
if [[ -f "$LOG_FILE" ]]; then
  size="$(stat -c %s "$LOG_FILE" 2>/dev/null || stat -f %z "$LOG_FILE" 2>/dev/null || echo 0)"
  if [[ "$size" -ge "$LOG_MAX_BYTES" ]]; then
    mv -f "$LOG_FILE" "${LOG_FILE}.1"
  fi
fi
{
  echo "[$timestamp] cpu=${cpu_pct}% mem=${mem_pct}% disk_max=${disk_max}% load=${load1},${load5},${load15} exit=${status}"
  for w in "${warnings[@]:-}"; do [[ -n "$w" ]] && echo "[$timestamp] $w"; done
} >> "$LOG_FILE"

if [[ "$JSON" -eq 1 ]]; then
  warn_json=""
  for w in "${warnings[@]:-}"; do
    [[ -n "$w" ]] || continue
    esc="${w//\\/\\\\}"; esc="${esc//\"/\\\"}"
    warn_json+="\"$esc\","
  done
  printf '{"timestamp":"%s","cpu_percent":%s,"memory_percent":%s,"disk_max_percent":%s,"load":{"1m":%s,"5m":%s,"15m":%s},"warnings":[%s],"exit_code":%s}\n' \
    "$timestamp" "$cpu_pct" "$mem_pct" "$disk_max" \
    "$load1" "$load5" "$load15" "${warn_json%,}" "$status"
else
  echo "System health at $timestamp"
  echo "CPU usage:    ${cpu_pct}% (warn >= ${CPU_WARN}%)"
  echo "Memory usage: ${mem_pct}% (warn >= ${MEM_WARN}%)"
  echo "Load average: ${load1} ${load5} ${load15} (1m 5m 15m)"
  echo "Disk usage (warn >= ${DISK_WARN}%):"
  printf '%s' "$disk_report"
  echo "Top 5 processes by memory:"
  echo "$top5"
  for w in "${warnings[@]:-}"; do [[ -n "$w" ]] && echo "$w"; done
  case "$status" in
    0) echo "Status: OK" ;;
    1) echo "Status: WARNING" ;;
    2) echo "Status: CRITICAL" ;;
  esac
fi

exit "$status"
