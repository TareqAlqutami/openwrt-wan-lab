#!/bin/sh
# =============================================================================
# lab_wan.sh - LAB ONLY. Run inside the OpenWrt container.
# Plugs / unplugs a feeder NIC the way a user would on a real router: it makes (or deletes) a DHCP-client
# interface for the port. Everything after that (firewall zone, LAN bridge, load balancing, ...) is the job of
# whatever you run in the router (see docs/EXTENDING.md).
#
#   lab_wan.sh add <dev>   release Docker's address on <dev>, create DHCP-client interface wan_<dev>
#   lab_wan.sh del <dev>   delete that interface
#
# Why the Docker address is removed: Docker puts an IP and a default route (via the HOST) on every NIC.
# A router's WAN port has neither until DHCP answers, and the default route would bypass the feeders.
# Why a metric is set: every uplink gets a different route metric (10, 20, ...). The lowest metric is the
# uplink a plain router sends its traffic through, so a speed test measures that feeder.
# Why a client-id is set: netifd's default one (ff + IAID + DUID) is malformed in this container because
# the DUID is normally generated at first boot (udhcpc exits with "malformed hex string"). We use the
# standard type-1 id: 01 + MAC.
# =============================================================================
set -eu

# wan_<dev>, with every character that UCI names do not allow replaced by "_"  (eth2 -> wan_eth2)
iface_name() { printf 'wan_%s' "$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }

# next_metric: 10 above the highest metric used by another lab WAN (10, 20, 30, ...).
next_metric() {
    uci show network | sed -n "s/^network\.wan_[A-Za-z0-9_]*\.metric='\([0-9]*\)'\$/\1/p" \
        | sort -n | awk '{m=$1} END {print m+10}'
}

# True when netifd is running, so a config reload makes sense.
netifd_running() { ubus -t 1 list network >/dev/null 2>&1; }

cmd_add() {
    dev="$1"; name="$(iface_name "$dev")"
    ip addr flush dev "$dev"
    ip link set "$dev" up
    while ip route del default dev "$dev" 2>/dev/null; do :; done

    uci -q delete "network.$name" || true
    uci set "network.$name=interface"
    uci set "network.$name.device=$dev"
    uci set "network.$name.proto=dhcp"
    uci set "network.$name.metric=$(next_metric)"
    uci set "network.$name.clientid=01$(tr -d ':' <"/sys/class/net/$dev/address")"
    uci commit network
    if netifd_running; then ubus call network reload; fi
    echo "added DHCP client '$name' on $dev"
}

cmd_del() {
    name="$(iface_name "$1")"
    uci -q delete "network.$name" || true
    uci commit network
    if netifd_running; then ubus call network reload; fi
    echo "removed DHCP client '$name'"
}

[ $# -eq 2 ] || { sed -n '/^#   lab_wan.sh add/,/^#   lab_wan.sh del/p' "$0"; exit 1; }
case "$1" in
    add) cmd_add "$2" ;;
    del) cmd_del "$2" ;;
    *)   echo "usage: lab_wan.sh add|del <dev>"; exit 1 ;;
esac
