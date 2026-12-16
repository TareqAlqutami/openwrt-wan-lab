#!/bin/sh
# =============================================================================
# lab_diag.sh - run INSIDE the OpenWrt container; prints the state needed to see which layer is broken for each
# uplink (an interface configured as DHCP client):
#   docker compose exec openwrt-router /scripts/lab_diag.sh [target_ip]
#   target_ip  host pinged through every uplink (default: $LAB_TARGET_IP = the iperf server)
# =============================================================================
command -v uci >/dev/null 2>&1 || {
    echo "Run this inside the container: docker compose exec openwrt-router /scripts/lab_diag.sh"; exit 1; }

TARGET="${1:-${LAB_TARGET_IP:-1.1.1.1}}"

# uplinks: "<interface> <device>" for every DHCP-client interface (read with /lib/functions.sh)
uplinks() (
    . /lib/functions.sh
    config_load network
    _up() { local p d; config_get p "$1" proto; [ "$p" = dhcp ] || return 0
            config_get d "$1" device; [ -n "$d" ] && echo "$1 $d"; return 0; }
    config_foreach _up interface
)

echo "== daemons / ubus objects =="
ps | grep -E 'ubusd|netifd|procd|uhttpd|logd|udhcpc' | grep -v grep
ubus -t 3 list 2>/dev/null | grep -E '^(service|network)$' || echo "MISSING ubus objects 'service'/'network'"
ubus -t 3 call network.interface dump >/dev/null 2>&1 && echo "netifd answers ubus" || echo "FAIL: netifd does not answer 'network.interface dump'"

echo "== uplinks (DHCP clients) =="
uplinks

echo "== per uplink (target $TARGET) =="
uplinks | while read -r name dev; do
    addr="$(ip -4 -o addr show dev "$dev" | awk '{print $4; exit}')"
    gw="$(ip -4 route show default dev "$dev" | awk '{print $3; exit}')"
    echo "-- $name ($dev): addr=${addr:-NONE} gw=${gw:-NONE}"
    [ -n "$addr" ] || { echo "   FAIL no lease (feeder up? 'logread | grep -i udhcpc')"; continue; }
    [ -n "$gw" ]   || { echo "   FAIL lease but no default route"; continue; }
    ping -c 2 -W 1 -I "$dev" "$gw"     >/dev/null 2>&1 && echo "   ok   gateway $gw"          || echo "   FAIL gateway $gw (L2 problem)"
    ping -c 2 -W 2 -I "$dev" "$TARGET" >/dev/null 2>&1 && echo "   ok   $TARGET via feeder" || echo "   FAIL $TARGET via feeder (blackholed? NAT?)"
done

echo "== LuCI (rpcd + uhttpd) =="
ps | grep -E 'rpcd|uhttpd' | grep -v grep
login="$(ubus -t 5 call session login '{"username":"root","password":""}' 2>&1)"
if echo "$login" | grep -q ubus_rpc_session; then echo "rpcd login as root with an empty password: ok"
else echo "rpcd login as root with an empty password: FAILED:"; echo "$login" | head -3; fi
echo "-- uhttpd log (last 10 lines):"; tail -n 10 /tmp/uhttpd.log 2>/dev/null || echo "(no log)"

echo "== routes =="
ip route
# every default route must come from an uplink (DHCP routes carry a metric; Docker's own has none)
if ip route show default | grep -qv metric; then
    echo "WARNING: a default route without a metric exists (Docker's route via the host?): traffic bypasses the uplinks."
    echo "         fix: ip route del default via <that gateway>   (the entrypoint normally removes it)"
fi
echo "== firewall: zones that accept input per device =="
nft list chain inet fw4 input 2>/dev/null | grep -E 'jump input_' || echo "(fw4 not loaded?)"

echo "== recent log (netifd / udhcpc) =="
logread 2>/dev/null | grep -Ei 'netifd|udhcpc' | tail -20