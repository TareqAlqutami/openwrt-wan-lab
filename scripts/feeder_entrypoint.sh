#!/bin/sh
# =============================================================================
# feeder_entrypoint.sh - LAB ONLY. One simulated ISP ("feeder").
#
# The container has two NICs:
#   uplink  the NIC that routes to the iperf server (= "the internet")
#   feed    the other one; faces the router and carries its DHCP lease
# It acts as: DHCP server on `feed` (this container is the router's gateway), NAT from feed to uplink, and a
# rate limit in both directions. No subnet is assumed: everything is derived from the container's own addresses.
#
# Environment
#   IPERF_SERVER_IP   required; identifies the uplink NIC
#   RATE_UP_MBIT      router -> internet limit (default RATE_MBIT, default 20)
#   RATE_DOWN_MBIT    internet -> router limit (default RATE_MBIT, default 20)
#
# /tmp/feeder.env records the chosen NICs and rates for wanctl.sh (outage / rate changes from the host).
# =============================================================================
set -eu

RATE_UP_MBIT="${RATE_UP_MBIT:-${RATE_MBIT:-20}}"
RATE_DOWN_MBIT="${RATE_DOWN_MBIT:-${RATE_MBIT:-20}}"
[ -n "${IPERF_SERVER_IP:-}" ] || { echo "[feeder] IPERF_SERVER_IP is required"; exit 1; }

# Docker's ethN order is not stable: derive the roles from routing and addresses.
UPLINK="$(ip -o -4 route get "$IPERF_SERVER_IP" | awk '{for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')"
FEED="$(ip -o -4 addr show | awk -v up="$UPLINK" '$2 != "lo" && $2 != up {print $2; exit}')"
[ -n "$UPLINK" ] && [ -n "$FEED" ] || { echo "[feeder] need two NICs (uplink=$UPLINK feed=$FEED)"; exit 1; }
echo "[feeder] feed=$FEED uplink=$UPLINK up=${RATE_UP_MBIT}mbit down=${RATE_DOWN_MBIT}mbit"

sysctl -w net.ipv4.ip_forward=1 >/dev/null

# NAT: the iperf server cannot route back to the router's own address, so masquerade behind the uplink IP.
iptables -t nat -A POSTROUTING -o "$UPLINK" -j MASQUERADE
iptables -A FORWARD -i "$FEED"   -o "$UPLINK" -j ACCEPT
iptables -A FORWARD -i "$UPLINK" -o "$FEED"   -m state --state RELATED,ESTABLISHED -j ACCEPT

# Rate limits: upload leaves through the uplink NIC, download leaves through the feed NIC.
tc qdisc replace dev "$UPLINK" root tbf rate "${RATE_UP_MBIT}mbit"   burst 64k latency 50ms
tc qdisc replace dev "$FEED"   root tbf rate "${RATE_DOWN_MBIT}mbit" burst 64k latency 50ms

cat >/tmp/feeder.env <<EOT
FEED_IFACE=$FEED
UPLINK_IFACE=$UPLINK
RATE_UP_MBIT=$RATE_UP_MBIT
RATE_DOWN_MBIT=$RATE_DOWN_MBIT
EOT

# DHCP for the router: pool .100-.180 of our own /24 (the lab creates /24 networks), gateway = this container.
FEED_IP="$(ip -o -4 addr show dev "$FEED" | awk '{split($4,a,"/"); print a[1]; exit}')"
NET="${FEED_IP%.*}"
cat >/tmp/dnsmasq.conf <<EOT
interface=$FEED
bind-interfaces
dhcp-authoritative
log-dhcp
log-facility=-
dhcp-range=$NET.100,$NET.180,255.255.255.0,12h
dhcp-option=option:router,$FEED_IP
dhcp-option=option:dns-server,$FEED_IP
EOT
dnsmasq -k --conf-file=/tmp/dnsmasq.conf >/tmp/dnsmasq.log 2>&1 &

exec tail -f /dev/null
