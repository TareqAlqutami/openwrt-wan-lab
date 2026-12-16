#!/bin/sh
# =============================================================================
# openwrt_entrypoint.sh - LAB ONLY (nothing here is needed on a real router)
#
# Turns the container into something that looks like a freshly flashed router, then starts the
# services by hand (the container runs no init system):
#   1. fake LAN ports      dummy devices named after /etc/board.json (lan1..lan4)
#   2. WAN ports           every NIC whose address starts with $WAN_SUBNET_PREFIX is a feeder link.
#                          Docker's default routes are removed, so only the uplinks' DHCP routes remain.
#                          Each becomes a DHCP-client interface (lab_wan.sh) - the only place in the
#                          whole setup that knows the feeder subnets.
#   3. management NIC      any other NIC (LuCI); gets its own firewall zone, otherwise fw4 drops it
#   4. services            logd, ubusd, netifd, rpcd, fw4, procd, uhttpd
# Extension point: if /payload/lab-init.sh exists it is sourced after step 2, before the services start.
#
# Environment: WAN_SUBNET_PREFIX (default 172.30.)
# =============================================================================
set -eu

WAN_SUBNET_PREFIX="${WAN_SUBNET_PREFIX:-172.30.}"
BOARD_JSON=/etc/board.json
log() { echo "[openwrt-entrypoint] $(date '+%F %T') $*"; }

# ---- 1. fake LAN ports, as listed in board.json ------------------------------------------------
for port in $(jsonfilter -i "$BOARD_JSON" -e '@.network.lan.ports[*]' 2>/dev/null); do
    ip link show "$port" >/dev/null 2>&1 || ip link add "$port" type dummy
    ip link set "$port" up
done

# ---- 2. feeder NICs -> DHCP clients ------------------------------------------------------------
# Docker's ethN order is not stable, so NICs are found by address. Sorted by subnet, so WAN order is stable.
WAN_DEVS="$(ip -o -4 addr show | awk -v p="${WAN_SUBNET_PREFIX}" '
    $2 != "lo" && index($4, p) == 1 { split($4, a, "."); print a[3], $2 }' \
    | sort -n | awk '!seen[$2]++ {print $2}' | tr '\n' ' ')"

# board.json describes a WAN port called "wan" that does not exist in a container: drop the default
# wan/wan6 interfaces so only real feeder NICs are uplinks.
uci -q delete network.wan  || true
uci -q delete network.wan6 || true
uci commit network
for dev in $WAN_DEVS; do sh /scripts/lab_wan.sh add "$dev"; done
log "feeder NICs (prefix ${WAN_SUBNET_PREFIX}): ${WAN_DEVS:-none}"

# removes the default network.globals ip6 uci-prefix and duid since they cause errors in Luci
uci -q delete network.globals.ula_prefix || true
uci -q delete network.globals.dhcp_default_duid || true
uci commit network

# Docker also installs a default route via the HOST on one NIC (here: the management NIC, metric 0). It would beat
# the uplinks' DHCP routes (metric 10, 20, ...) and send all traffic to the Docker host, which cannot reach the
# iperf network. Remove every default route now; netifd adds the uplinks' routes later. The management NIC
# stays reachable through its connected route (LuCI keeps working).
while ip route del default 2>/dev/null; do :; done

# Extension point: your own setup (write config files, export variables, ...) - see docs/EXTENDING.md.
if [ -r /payload/lab-init.sh ]; then
    log "sourcing /payload/lab-init.sh"
    . /payload/lab-init.sh
fi

# ---- 3. management NIC (LuCI) -------------------------------------------------------------------
# WAN NICs have no address after step 2, so the NIC that still has one (and is not lo) is management.
MGMT_DEV="$(ip -o -4 addr show | awk '$2 != "lo" {print $2; exit}')"
if [ -n "${MGMT_DEV}" ]; then
    uci -q delete firewall.lab_mgmt || true
    uci set firewall.lab_mgmt='zone'
    uci set firewall.lab_mgmt.name='mgmt'
    uci add_list firewall.lab_mgmt.device="${MGMT_DEV}"
    uci set firewall.lab_mgmt.input='ACCEPT'
    uci set firewall.lab_mgmt.output='ACCEPT'
    uci set firewall.lab_mgmt.forward='REJECT'
    uci commit firewall
    log "management NIC ${MGMT_DEV} -> firewall zone 'mgmt'"
else
    log "WARNING: no management NIC found, LuCI will not be reachable"
fi

# ---- 4. kernel knobs and services ----------------------------------------------------------------
echo 1 >/proc/sys/net/ipv4/ip_forward
for f in /proc/sys/net/ipv4/conf/*/rp_filter; do echo 2 >"$f" 2>/dev/null || true; done   # loose rp_filter: several WANs

# Directories OpenWrt's init normally creates.
mkdir -p /var/lock /var/run/ubus /var/state /tmp/run /tmp/log /tmp/resolv.conf.d /tmp/dnsmasq.d /tmp/state

# logd first: netifd, udhcpc and hotplug scripts log to syslog; read it with `logread`.
if command -v logd >/dev/null 2>&1; then logd -S 64 >/tmp/logd.log 2>&1 & sleep 1; fi

ubusd -s /var/run/ubus/ubus.sock >/tmp/ubusd.log 2>&1 &
for _ in $(seq 1 10); do [ -S /var/run/ubus/ubus.sock ] && break; sleep 1; done
netifd -s /var/run/ubus/ubus.sock >/tmp/netifd.log 2>&1 &     # reads the config written above
sleep 2
rpcd -s /var/run/ubus/ubus.sock -t 30 >/tmp/rpcd.log 2>&1 &   # LuCI
fw4 start >/tmp/fw4.log 2>&1 || log "WARNING: fw4 start failed, see /tmp/fw4.log"
procd -s /var/run/ubus/ubus.sock >/tmp/procd.log 2>&1 &       # registers the ubus 'service' object used by /etc/init.d
sleep 1
ubus list 2>/dev/null | grep -qx service || log "WARNING: ubus object 'service' missing: /etc/init.d scripts will fail"
uhttpd -f -h /www -r OpenWrt -x /cgi-bin -u /ubus -t 60 -T 30 -k 20 -A 1 -n 3 -N 100 -R -p 0.0.0.0:80 >/tmp/uhttpd.log 2>&1 &

log "Ready. Shell: docker compose -f docker/docker-compose.yml exec openwrt-router sh   |  your scripts: /payload   |  health report: /scripts/lab_diag.sh"
exec tail -f /dev/null