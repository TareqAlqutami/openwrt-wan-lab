#!/bin/sh
# =============================================================================
# speedtest.sh - run the iperf3 speed test from the router container, from the HOST.
#
#   docker/speedtest.sh [connections=10] [seconds=10]
#
# Prints exactly one line on stdout:
#   No of connections=10, time=10, upload speed=29.4Mbps, download speed=43.8Mbps
# (progress goes to stderr). Exit status 0 = measured, 1 = failure.
# Upload = router -> iperf server, download = server -> router. The feeders' rate limits
# (docker-compose.yml, or `docker/wanctl.sh rate`) cap what you can measure.
#
# Environment: ROUTER=openwrt-router  IPERF=iperf-server  IPERF_IP=<address override>
# (ROUTER / IPERF may be container names or compose service names.)
# =============================================================================
set -eu
ROUTER="${ROUTER:-openwrt-router}"
IPERF="${IPERF:-iperf-server}"

resolve() {
    n="$(docker inspect -f '{{.Name}}' "$1" 2>/dev/null || true)"
    [ -n "$n" ] || n="$(docker ps -a --filter "label=com.docker.compose.service=$1" --format '{{.Names}}' | head -n1)"
    [ -n "$n" ] || { echo "ERROR: container or compose service '$1' not found (is the lab up?)" >&2; exit 1; }
    echo "${n#/}"
}

ROUTER="$(resolve "$ROUTER")"
IPERF="$(resolve "$IPERF")"
IPERF_IP="${IPERF_IP:-$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$IPERF" | awk '{print $1}')}"
exec docker exec "$ROUTER" sh /scripts/test_openwrt_speedtest.sh "$IPERF_IP" "${1:-10}" "${2:-10}"
