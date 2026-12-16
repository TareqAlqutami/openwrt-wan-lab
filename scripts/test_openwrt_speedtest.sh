#!/bin/sh
# =============================================================================
# test_openwrt_speedtest.sh - measure router throughput with iperf3. Runs INSIDE the OpenWrt container.
#
#   test_openwrt_speedtest.sh <iperf_server_ip> [connections] [seconds]       (defaults: 10 connections, 10 s)
#
# Output contract (for other scripts):
#   stdout  exactly ONE line, printed at the very end and only on success:
#             No of connections=10, time=10, upload speed=29.4Mbps, download speed=43.8Mbps
#   stderr  progress and error messages
#   exit    0 = both speeds measured, 1 = failure (no stdout line)
# Callers read the line from stdout (e.g. test_loadbalancing.sh) or parse it with sed.
#
# WAIT_SECONDS (env, default 60): how long to wait for the iperf3 server to become reachable.
# Speeds are what the RECEIVER got (end.sum_received of iperf3's JSON), in Mbit/s, one decimal.
# Upload = router -> server; download = server -> router (iperf3 -R). The first OMIT_SECONDS of each run
# (TCP slow start) are not counted, so the real run takes about seconds + OMIT_SECONDS per direction.
# Load balancers usually spread CONNECTIONS, not packets: use several connections when more than one uplink is used.
# =============================================================================
set -eu

SERVER_IP="${1:-}"
CONNECTIONS="${2:-10}"
SECONDS_PER_TEST="${3:-10}"
OMIT_SECONDS="${OMIT_SECONDS:-2}"

log() { echo "[openwrt-speedtest] $(date '+%F %T') $*" >&2; }

if [ -z "$SERVER_IP" ]; then
    sed -n '/^#   test_openwrt_speedtest.sh/,/^# Callers/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 1
fi

if ! command -v iperf3 >/dev/null 2>&1; then
    log "iperf3 not found, installing"
    if command -v apk >/dev/null 2>&1; then apk add --no-cache iperf3 >/dev/null
    else log "ERROR: cannot install iperf3 automatically"; exit 1; fi
fi
command -v jsonfilter >/dev/null 2>&1 || { log "ERROR: jsonfilter not found"; exit 1; }

RESULT_FILE="$(mktemp)"
trap 'rm -f "$RESULT_FILE"' EXIT

# measure <label> [extra iperf3 options]: run iperf3 and print the received throughput in Mbit/s.
# (The JSON goes through a file: it can exceed the size of a command-line argument.)
measure() {
    label="$1"; shift
    log "$label test: $CONNECTIONS connections, ${SECONDS_PER_TEST}s"
    iperf3 -c "$SERVER_IP" -P "$CONNECTIONS" -t "$SECONDS_PER_TEST" -O "$OMIT_SECONDS" -J "$@" >"$RESULT_FILE" 2>/dev/null || true
    err="$(jsonfilter -i "$RESULT_FILE" -e '@.error' 2>/dev/null || true)"
    [ -z "$err" ] || { log "ERROR: iperf3: $err"; return 1; }
    bps="$(jsonfilter -i "$RESULT_FILE" -e '@.end.sum_received.bits_per_second' 2>/dev/null || true)"
    [ -n "$bps" ] || { log "ERROR: no result in the iperf3 output (server ${SERVER_IP}:5201 reachable?)"; return 1; }
    mbps="$(awk -v b="$bps" 'BEGIN { printf "%.1f", b / 1000000 }')"
    log "$label: ${mbps} Mbit/s"
    echo "$mbps"
}

# Right after `docker compose up` the router still needs a few seconds to get its DHCP leases: retry for up to
# WAIT_SECONDS (default 60) instead of failing on the first attempt.
WAIT_SECONDS="${WAIT_SECONDS:-60}"
log "waiting for the iperf3 server ${SERVER_IP}:5201 (up to ${WAIT_SECONDS}s)"
start="$(date +%s)"
until iperf3 -c "$SERVER_IP" -t 1 --connect-timeout 3000 >/dev/null 2>&1; do
    if [ $(( $(date +%s) - start )) -ge "$WAIT_SECONDS" ]; then
        log "ERROR: cannot reach iperf3 server at ${SERVER_IP}:5201 after ${WAIT_SECONDS}s"
        log "see which layer is broken:  docker compose -f docker/docker-compose.yml exec openwrt-router /scripts/lab_diag.sh"
        exit 1
    fi
    sleep 2
done

UPLOAD="$(measure upload)"          || exit 1
DOWNLOAD="$(measure download -R)"   || exit 1

echo "No of connections=${CONNECTIONS}, time=${SECONDS_PER_TEST}, upload speed=${UPLOAD}Mbps, download speed=${DOWNLOAD}Mbps"