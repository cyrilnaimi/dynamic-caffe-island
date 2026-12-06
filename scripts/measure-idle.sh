#!/usr/bin/env bash
# scripts/measure-idle.sh
# ---------------------------------------------------------------------------
# Idle resource-footprint probe for SC-004.
#
#   Apple-silicon (macos-14 runner, task T064):       ≤ 1.0% CPU avg, ≤ 50 MB RSS
#   Intel 2018+   (macos-13 runner, task T064-intel): ≤ 2.0% CPU avg, ≤ 75 MB RSS
#
# Launches the built .app bundle, excludes a warm-up window, then samples CPU%
# (via `ps`) and RSS (via `ps`/`top`) once per second for the configured
# duration. Emits one CSV line on stdout:
#
#   avg_cpu_pct,peak_cpu_pct,avg_rss_mb,peak_rss_mb
#
# Exits 0 if both avg values are within budget, non-zero otherwise. A single
# per-second spike exceeding 2× the budget also fails the run (per spec §SC-004
# probe environment).
#
# Glances (feature 002): --include-children adds the CPU time of helper
# processes (claude, gh) to the average; --app-args passes launch arguments,
# e.g. --app-args "-glance.usage.enabled YES -glance.inbox.enabled YES
#   -glance.inbox.confirmedUseOfGH YES -glance.usage.intervalMinutes 10".
#
# Shared implementation — T064 invokes with defaults; T064-intel invokes as:
#   scripts/measure-idle.sh --duration 1200 --max-cpu 2.0 --max-rss 75
# ---------------------------------------------------------------------------

set -euo pipefail
# Numbers with a dot whatever the user's locale (awk/printf/ps would
# otherwise print "2,17" on a French Mac and break the parsing).
export LC_ALL=C

DURATION=600            # seconds of measurement (after warm-up)
MAX_CPU="1.0"           # %, arithmetic mean of per-second samples
MAX_RSS=50              # MB, arithmetic mean of per-second samples
WARMUP=30               # seconds excluded from the mean
SPIKE_MULTIPLIER=2      # per-sample CPU ceiling as multiple of MAX_CPU
APP_PATH="${APP_PATH:-DerivedData/Build/Products/Debug/Caffe Island.app}"
PROCESS_NAME="${PROCESS_NAME:-Caffe Island}"
INCLUDE_CHILDREN=0      # --include-children: add helper processes' CPU (claude, gh)
APP_ARGS=()             # --app-args "…": launch arguments, e.g. to turn glances on

while [[ $# -gt 0 ]]; do
    case "$1" in
        --duration) DURATION="$2"; shift 2 ;;
        --max-cpu)  MAX_CPU="$2"; shift 2 ;;
        --max-rss)  MAX_RSS="$2"; shift 2 ;;
        --warmup)   WARMUP="$2"; shift 2 ;;
        --app)      APP_PATH="$2"; shift 2 ;;
        --include-children) INCLUDE_CHILDREN=1; shift ;;
        --app-args) read -r -a APP_ARGS <<< "$2"; shift 2 ;;
        -h|--help)
            sed -n '2,/^# ---*$/p' "$0" | sed 's/^# \?//'
            exit 0 ;;
        *) echo "measure-idle.sh: unknown arg: $1" >&2; exit 2 ;;
    esac
done

if [[ ! -d "$APP_PATH" ]]; then
    echo "measure-idle.sh: app bundle not found: $APP_PATH" >&2
    echo "  set APP_PATH or pass --app <path>" >&2
    exit 2
fi

# Launch the app (no Dock icon — LSUIElement=YES keeps it menubar-only)
if (( ${#APP_ARGS[@]} )); then
    open -n "$APP_PATH" --args "${APP_ARGS[@]}"
else
    open -n "$APP_PATH"
fi
sleep 1
PID=$(pgrep -xn "$PROCESS_NAME" || true)
if [[ -z "$PID" ]]; then
    echo "measure-idle.sh: process '$PROCESS_NAME' not found after open -n" >&2
    exit 2
fi
trap 'kill "$PID" 2>/dev/null || true' EXIT

echo "probe pid=$PID duration=${DURATION}s warmup=${WARMUP}s budget=${MAX_CPU}%/${MAX_RSS}MB" >&2

# Warm-up excluded from the mean
sleep "$WARMUP"

sum_cpu=0; peak_cpu=0; spike_cpu=0
sum_rss=0; peak_rss=0
n=0
# Helper processes (feature 002 glances) live ~1–2 s, too short for ps's
# %cpu average. Track each child's cumulative CPU time instead (highest value
# seen per pid) and add it to the app's average. The spike rule stays
# app-only: a helper legitimately bursts for about a second per refresh.
CHILD_TIMES=$(mktemp -t measure-idle-children)
trap 'kill "$PID" 2>/dev/null || true; rm -f "$CHILD_TIMES"' EXIT
cpu_seconds() { # [[dd-]hh:]mm:ss.cc → seconds
    awk -F'[-:]' '{ s=0; for (i=1;i<=NF;i++) s=s*60+$i; if (NF==4) s=$1*86400+$2*3600+$3*60+$4; printf "%.2f", s }' <<< "$1"
}
end=$(( $(date +%s) + DURATION ))
spike_ceiling=$(awk -v m="$MAX_CPU" -v k="$SPIKE_MULTIPLIER" 'BEGIN{printf "%.3f", m*k}')

while (( $(date +%s) < end )); do
    line=$(ps -o %cpu=,rss= -p "$PID" 2>/dev/null || true)
    if [[ -z "$line" ]]; then
        echo "measure-idle.sh: process $PID died during probe" >&2
        exit 2
    fi
    cpu=$(echo "$line" | awk '{print $1}')
    rss_kb=$(echo "$line" | awk '{print $2}')
    rss_mb=$(awk -v k="$rss_kb" 'BEGIN{printf "%.2f", k/1024}')

    sum_cpu=$(awk -v s="$sum_cpu" -v c="$cpu" 'BEGIN{printf "%.4f", s+c}')
    sum_rss=$(awk -v s="$sum_rss" -v r="$rss_mb" 'BEGIN{printf "%.4f", s+r}')
    peak_cpu=$(awk -v p="$peak_cpu" -v c="$cpu" 'BEGIN{printf "%.2f", (c>p)?c:p}')
    peak_rss=$(awk -v p="$peak_rss" -v r="$rss_mb" 'BEGIN{printf "%.2f", (r>p)?r:p}')

    # Detect > 2× budget spike (spec §SC-004)
    if awk -v c="$cpu" -v s="$spike_ceiling" 'BEGIN{exit !(c+0>s+0)}'; then
        spike_cpu=$(awk -v p="$spike_cpu" -v c="$cpu" 'BEGIN{printf "%.2f", (c>p)?c:p}')
    fi
    if (( INCLUDE_CHILDREN )); then
        for child in $(pgrep -P "$PID" 2>/dev/null); do
            t=$(ps -o time= -p "$child" 2>/dev/null | tr -d ' ')
            [[ -n "$t" ]] && echo "$child $(cpu_seconds "$t")" >> "$CHILD_TIMES"
        done
    fi
    n=$((n+1))
    sleep 1
done

child_cpu_s=0
if (( INCLUDE_CHILDREN )); then
    child_cpu_s=$(awk '{ if ($2 > m[$1]) m[$1] = $2 } END { s = 0; for (p in m) s += m[p]; printf "%.2f", s }' "$CHILD_TIMES")
    echo "children: ${child_cpu_s}s CPU over ${n}s" >&2
fi

avg_cpu=$(awk -v s="$sum_cpu" -v n="$n" -v c="$child_cpu_s" 'BEGIN{printf "%.3f", s/n + 100*c/n}')
avg_rss=$(awk -v s="$sum_rss" -v n="$n" 'BEGIN{printf "%.2f", s/n}')

# CSV output on stdout
echo "${avg_cpu},${peak_cpu},${avg_rss},${peak_rss}"

fail=0
if awk -v a="$avg_cpu" -v m="$MAX_CPU" 'BEGIN{exit !(a+0>m+0)}'; then
    echo "FAIL: avg_cpu=${avg_cpu}% > max=${MAX_CPU}%" >&2
    fail=1
fi
if awk -v a="$avg_rss" -v m="$MAX_RSS" 'BEGIN{exit !(a+0>m+0)}'; then
    echo "FAIL: avg_rss=${avg_rss}MB > max=${MAX_RSS}MB" >&2
    fail=1
fi
if awk -v s="$spike_cpu" 'BEGIN{exit !(s+0>0)}'; then
    echo "FAIL: CPU spike=${spike_cpu}% exceeded ${SPIKE_MULTIPLIER}× budget (${spike_ceiling}%)" >&2
    fail=1
fi

exit "$fail"
