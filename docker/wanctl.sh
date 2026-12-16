#!/bin/sh
# =============================================================================
# wanctl.sh - control the simulated ISPs ("feeders") of the multi-WAN lab from the HOST.
#
#   wanctl.sh status [feeder]                  link state, blackhole flag and rate limits
#   wanctl.sh list                             names of all feeder containers, one per line
#   wanctl.sh add [up_mbit] [down_mbit]        create a NEW feeder + network, plug it into the router
#   wanctl.sh remove <feeder>                  unplug the router, delete the feeder (and its network)
#   wanctl.sh blackhole <feeder>               upstream outage: link stays UP, traffic is dropped
#                                              (only failed pings reveal it: realistic, slower to detect)
#   wanctl.sh linkdown <feeder>                carrier loss on the router-facing NIC (fast failover)
#   wanctl.sh rate <feeder> <up_mbit> <down_mbit>
#   wanctl.sh restore <feeder>                 undo blackhole/linkdown and reset the rates
#
# `add` does what plugging a new ISP into a router does: new Docker network + feeder container, router
# attached to the network, and the router NIC turned into a DHCP client (lab_wan.sh). What the router does with
# the new uplink is up to the scripts you run in it (e.g. a script from /payload).
#
# Notes
#  - Do NOT use `docker network disconnect` to simulate outages: the NIC vanishes. Use blackhole/linkdown.
#  - Feeders made by `add` are not in the compose file; remove them (or `docker rm -f`) before `compose down`.
#
# Environment (defaults match the compose file)
#   ROUTER=openwrt-router   IPERF=iperf-server   WAN_SUBNET_PREFIX=172.30.  (must equal the router's value)
#     ROUTER / IPERF / <feeder> may be a container name OR a compose service name: compose prefixes names with
#     the project (e.g. docker-openwrt-router-1) unless the file sets container_name.
#   FEEDER_IMAGE=<auto: image of an existing feeder>   SCRIPTS_DIR=<repo>/scripts
#   DEFAULT_UP=10  DEFAULT_DOWN=15   (rates for `add` without arguments, Mbit/s)
# =============================================================================
set -eu

ROUTER="${ROUTER:-openwrt-router}"
IPERF="${IPERF:-iperf-server}"
WAN_SUBNET_PREFIX="${WAN_SUBNET_PREFIX:-172.30.}"
FEEDER_IMAGE="${FEEDER_IMAGE:-}"
SCRIPTS_DIR="${SCRIPTS_DIR:-}"
DEFAULT_UP="${DEFAULT_UP:-10}"
DEFAULT_DOWN="${DEFAULT_DOWN:-15}"
LABEL=lab.wanctl                      # marks the networks and containers created by `add`

die() { echo "ERROR: $*" >&2; exit 1; }
usage() { sed -n '/^#   wanctl.sh status/,/^#   wanctl.sh restore/p' "$0" | sed 's/^#//'; exit 1; }
is_number() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }

# ----------------------------------------------------------------------------- docker lookups
# resolve <container-or-compose-service>: print the real container name. Works whatever project name
# compose used (the project is the folder name, e.g. "docker", so names may be docker-<service>-1).
resolve() {
    n="$(docker inspect -f '{{.Name}}' "$1" 2>/dev/null || true)"
    [ -n "$n" ] || n="$(docker ps -a --filter "label=com.docker.compose.service=$1" --format '{{.Names}}' | head -n1)"
    [ -n "$n" ] || die "container or compose service '$1' not found"
    echo "${n#/}"
}

# feeder_containers: names of all feeders, compose-made (service feeder-*) or made by `add` (name feeder-*).
feeder_containers() {
    docker ps -a --format '{{.Names}} {{.Label "com.docker.compose.service"}}' \
        | awk '$1 ~ /^feeder-/ || $2 ~ /^feeder-/ {print $1}'
}

# Names of the networks a container is attached to.
networks_of() { docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$1"; }

# The network shared by all feeders and the iperf server ("upstream").
upstream_net() { networks_of "$IPERF" | awk '{print $1}'; }

# The feeder's router-facing network = its network that is not the upstream one.
wan_net_of() {
    up="$(upstream_net)"
    for n in $(networks_of "$1"); do [ "$n" != "$up" ] && echo "$n"; done | head -n1
}

# Name of the router NIC that sits in network <$1>. Matched by MAC address because the NIC has no
# IP after lab_wan.sh and its name (ethN) is assigned by Docker.
router_dev_for_net() {
    mac="$(docker network inspect -f '{{range $id,$c := .Containers}}{{if eq $c.Name "'"$ROUTER"'"}}{{$c.MacAddress}}{{end}}{{end}}' "$1")"
    [ -n "$mac" ] || return 1
    # The loop's exit status is that of its LAST iteration (usually a non-match = 1), so end with `true`:
    # callers test the output, and a spurious failure here made `add` report "NIC not found".
    docker exec "$ROUTER" sh -c 'for d in /sys/class/net/*; do [ "$(cat "$d/address")" = "$1" ] && basename "$d"; done; true' sh "$mac"
}

# Subnets of all Docker networks, to pick a free one.
used_subnets() { docker network ls -q | xargs docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}'; }

# Lowest N whose subnet <prefix>N.0/24 and container feeder-wanN are both unused.
next_index() {
    used="$(used_subnets)"; n=1
    while [ "$n" -lt 255 ]; do
        case " $used " in
            *" ${WAN_SUBNET_PREFIX}$n.0/24 "*) ;;
            *) docker inspect "feeder-wan$n" >/dev/null 2>&1 || { echo "$n"; return 0; } ;;
        esac
        n=$((n + 1))
    done
    die "no free feeder index"
}

# ----------------------------------------------------------------------------- commands
feeder_status() {
    echo "== $1 =="
    docker exec "$1" sh -c '. /tmp/feeder.env
        state=$(cat /sys/class/net/$FEED_IFACE/operstate)
        drop=no; iptables -C FORWARD -j DROP 2>/dev/null && drop=yes
        echo "feed=$FEED_IFACE($state) uplink=$UPLINK_IFACE blackhole=$drop"
        tc qdisc show dev $UPLINK_IFACE | head -1
        tc qdisc show dev $FEED_IFACE | head -1'
}

add_feeder() {
    up="${1:-$DEFAULT_UP}"; down="${2:-$DEFAULT_DOWN}"
    is_number "$up" && is_number "$down" || die "rates must be integers (Mbit/s)"

    ROUTER="$(resolve "$ROUTER")"; IPERF="$(resolve "$IPERF")"
    image="${FEEDER_IMAGE:-$(docker inspect -f '{{.Config.Image}}' "$(feeder_containers | head -n1)" 2>/dev/null || true)}"
    [ -n "$image" ] || die "no feeder image found: set FEEDER_IMAGE"
    scripts="${SCRIPTS_DIR:-$(cd "$(dirname "$0")/../scripts" && pwd)}"
    upnet="$(upstream_net)"
    iperf_ip="$(docker inspect -f '{{(index .NetworkSettings.Networks "'"$upnet"'").IPAddress}}' "$IPERF")"

    n="$(next_index)"
    name="feeder-wan$n"
    net="wanctl_wan${n}_net"
    echo "adding $name on network $net (${WAN_SUBNET_PREFIX}$n.0/24, up=${up} down=${down} Mbit/s)"

    docker network create --subnet "${WAN_SUBNET_PREFIX}$n.0/24" --label "$LABEL=1" "$net" >/dev/null
    docker create --name "$name" --label "$LABEL=1" --privileged --init \
        -e RATE_UP_MBIT="$up" -e RATE_DOWN_MBIT="$down" -e IPERF_SERVER_IP="$iperf_ip" \
        -v "$scripts:/scripts:ro" --network "$net" "$image" >/dev/null
    docker network connect "$upnet" "$name"         # both NICs must exist before the entrypoint runs
    docker start "$name" >/dev/null

    docker network connect "$net" "$ROUTER"         # a new NIC appears in the router
    dev="$(router_dev_for_net "$net" || true)"
    [ -n "$dev" ] || die "router NIC for $net not found (router=$ROUTER)"
    docker exec "$ROUTER" sh /scripts/lab_wan.sh add "$dev"
    echo "done: $name <-> router $dev (DHCP client created; it gets a lease from $name)."
}

remove_feeder() {
    f="$(resolve "$1")"; ROUTER="$(resolve "$ROUTER")"; IPERF="$(resolve "$IPERF")"
    net="$(wan_net_of "$f")"
    dev=""; [ -z "$net" ] || dev="$(router_dev_for_net "$net" || true)"
    if [ -n "$dev" ]; then
        docker exec "$ROUTER" sh /scripts/lab_wan.sh del "$dev" || true   # first: stop using the NIC
        docker network disconnect "$net" "$ROUTER" || true
    fi
    docker rm -f "$f" >/dev/null
    # Delete the network only if wanctl created it; compose owns the others.
    if [ -n "$net" ] && [ -n "$(docker network inspect -f '{{index .Labels "'"$LABEL"'"}}' "$net" 2>/dev/null)" ]; then
        docker network rm "$net" >/dev/null
    fi
    echo "removed $f"
}

need_feeder() { [ -n "${1:-}" ] || die "feeder name required"; }
# feeder <name-or-service>: the container name for the commands below.
feeder() { resolve "$1"; }

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
    status)
        if [ -n "${1:-}" ]; then
            feeder_status "$(feeder "$1")"
        else
            for f in $(feeder_containers); do feeder_status "$f"; done
        fi ;;
    list)      feeder_containers | sort ;;
    add)       add_feeder "$@" ;;
    remove)    need_feeder "$@"; remove_feeder "$1" ;;
    blackhole) need_feeder "$@"; f="$(feeder "$1")"
               docker exec "$f" sh -c 'iptables -C FORWARD -j DROP 2>/dev/null || iptables -I FORWARD 1 -j DROP'
               echo "$f: blackholed" ;;
    linkdown)  need_feeder "$@"; f="$(feeder "$1")"
               docker exec "$f" sh -c '. /tmp/feeder.env; ip link set "$FEED_IFACE" down'
               echo "$f: link down" ;;
    rate)      need_feeder "$@"; f="$(feeder "$1")"
               is_number "${2:-}" && is_number "${3:-}" || die "usage: rate <feeder> <up_mbit> <down_mbit>"
               docker exec "$f" sh -c '. /tmp/feeder.env
                   tc qdisc replace dev "$UPLINK_IFACE" root tbf rate "$1"mbit burst 64k latency 50ms
                   tc qdisc replace dev "$FEED_IFACE"   root tbf rate "$2"mbit burst 64k latency 50ms' sh "$2" "$3"
               echo "$f: up=$2 down=$3 Mbit/s" ;;
    restore)   need_feeder "$@"; f="$(feeder "$1")"
               docker exec "$f" sh -c '. /tmp/feeder.env
                   while iptables -D FORWARD -j DROP 2>/dev/null; do :; done
                   ip link set "$FEED_IFACE" up
                   tc qdisc replace dev "$UPLINK_IFACE" root tbf rate "${RATE_UP_MBIT}mbit"   burst 64k latency 50ms
                   tc qdisc replace dev "$FEED_IFACE"   root tbf rate "${RATE_DOWN_MBIT}mbit" burst 64k latency 50ms'
               echo "$f: restored" ;;
    *)         usage ;;
esac
