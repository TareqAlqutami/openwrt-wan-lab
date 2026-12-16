#!/bin/sh
# =============================================================================
# prepare_host.sh - make the HOST kernel ready for the lab.   sh docker/prepare_host.sh
# Containers share the host's kernel, so kernel modules must be loaded on the host, not in the containers:
#   sch_tbf   needed: the feeders use it to rate-limit each simulated ISP
#   others    nftables modules for the router's firewall; normally loaded on demand, loaded here to be safe
# REQUIRED_MODULES (env) adds to the list of modules that must be present, e.g.
#   REQUIRED_MODULES="sch_tbf my_module" sh docker/prepare_host.sh
# Needs sudo (modprobe). Exit 1 with a hint if a required module is not available.
# =============================================================================
REQUIRED="${REQUIRED_MODULES:-sch_tbf}"
OPTIONAL="nf_tables nf_conntrack nf_nat nft_ct nft_masq nft_reject_inet"

SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO="sudo"
KVER="$(uname -r)"

# have <module>: loaded, or compiled into the kernel.
have() {
    m="$(echo "$1" | tr '-' '_')"
    grep -q "^$m " /proc/modules 2>/dev/null && return 0
    grep -q "/$m.ko" "/lib/modules/$KVER/modules.builtin" 2>/dev/null
}

for m in $REQUIRED $OPTIONAL; do have "$m" || $SUDO modprobe "$m" 2>/dev/null || true; done

missing=""
for m in $REQUIRED; do have "$m" || missing="$missing $m"; done
if [ -n "$missing" ]; then
    echo "[prepare-host] ERROR: required kernel modules not available:$missing" >&2
    echo "[prepare-host] try: sudo modprobe$missing   (check: modinfo -F filename <module>)" >&2
    exit 1
fi
echo "[prepare-host] kernel $KVER: all required modules present"
