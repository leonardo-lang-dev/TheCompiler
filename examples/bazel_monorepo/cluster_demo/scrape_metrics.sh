#!/usr/bin/env bash
# Polls every node's GET /metrics/prometheus (docs/driver-model.md §8)
# on an interval and appends one NDJSON line per node per scrape to a
# log file — the "enrich it reading the metrics as well and store in
# log to analyze it" piece: this is the analysis trail docker-compose.yml's
# own containers don't produce on their own (their stdout, captured via
# `docker compose logs`, has the per-round dispatch_loop consistency
# line from main.leo — see this directory's README.md — but nothing
# about metrics trending over time).
#
# Runs on the HOST, not as a fifth container: the image is distroless
# (see Dockerfile's own header comment) — no shell, no curl inside it —
# so a scraper living in the same image is not an option without a
# second, heavier image just for this. curl against the already-exposed
# host ports (58700-58703, one per node, see docker-compose.yml) is
# simpler and needs nothing extra running.
#
# Each line: {"ts":<unix_seconds>,"node":"node-a","peer_count":N,
# "token_count":N,"task_count":N,"capacity_available_slots":N}
# — one flat JSON object per line (NDJSON), directly `jq`-able, e.g.:
#   jq -s 'group_by(.node) | map({node: .[0].node, max_peer_count: (map(.peer_count) | max)})' metrics.ndjson
#   jq 'select(.node=="node-a")' metrics.ndjson | jq -s 'map(.peer_count)'
set -uo pipefail

LOG_FILE="${1:-metrics.ndjson}"
INTERVAL_SECONDS="${2:-5}"
DURATION_SECONDS="${3:-0}"   # 0 = run until Ctrl-C

declare -A NODE_PORTS=(
    [node-a]=58700
    [node-b]=58701
    [node-c]=58702
    [node-d]=58703
)

# Pulls one `leonardo_<metric> <value>` line's value out of the
# Prometheus text-exposition body — sed, not a real parser: the format
# is fixed and simple enough (docs/driver-model.md §8's own "HELP/TYPE/
# sample, one gauge per stanza" shape) that a real parser would be
# needless weight for a demo script. Empty string (not 0) on a miss —
# the caller's own `${..:-null}` fallback turns that into JSON `null`,
# distinguishable from a genuine zero reading.
extract_metric() {
    local body="$1" name="$2"
    echo "$body" | sed -n "s/^${name} \\([0-9]*\\)\$/\\1/p" | head -1
}

echo "Scraping ${#NODE_PORTS[@]} node(s) every ${INTERVAL_SECONDS}s -> $LOG_FILE (Ctrl-C to stop)"

START_TS=$(date +%s)
while true; do
    NOW_TS=$(date +%s)
    for node in "${!NODE_PORTS[@]}"; do
        port="${NODE_PORTS[$node]}"
        body="$(curl -s --max-time 2 "http://localhost:${port}/metrics/prometheus" 2>/dev/null)"
        if [[ -z "$body" ]]; then
            echo "{\"ts\":${NOW_TS},\"node\":\"${node}\",\"reachable\":false}" >> "$LOG_FILE"
            continue
        fi
        peer_count="$(extract_metric "$body" leonardo_peer_count)"
        token_count="$(extract_metric "$body" leonardo_token_count)"
        task_count="$(extract_metric "$body" leonardo_task_count)"
        capacity="$(extract_metric "$body" leonardo_capacity_available_slots)"
        echo "{\"ts\":${NOW_TS},\"node\":\"${node}\",\"reachable\":true,\"peer_count\":${peer_count:-null},\"token_count\":${token_count:-null},\"task_count\":${task_count:-null},\"capacity_available_slots\":${capacity:-null}}" >> "$LOG_FILE"
    done

    if [[ "$DURATION_SECONDS" -gt 0 ]] && [[ $((NOW_TS - START_TS)) -ge "$DURATION_SECONDS" ]]; then
        echo "Reached ${DURATION_SECONDS}s duration, stopping."
        break
    fi
    sleep "$INTERVAL_SECONDS"
done
