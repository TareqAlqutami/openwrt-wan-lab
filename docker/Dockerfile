FROM openwrt/rootfs:x86-64-25.12.2

# Lab image: OpenWrt userland only (the kernel is the host's, so no kmod-*/tc packages are needed here).
# EXTRA_PACKAGES: optional extra apk packages, e.g.  docker compose build --build-arg EXTRA_PACKAGES="tcpdump"
ARG EXTRA_PACKAGES=""
RUN mkdir -p /var/lock && \
    apk update && \
    apk add --no-cache bash uhttpd ip-full iperf3 luci $EXTRA_PACKAGES && \
    command -v iperf3 && command -v uhttpd

# Static board description (RUTC50-like) -> deterministic /etc/config/network at build time.
RUN rm -rf /etc/board.d/*
COPY docker/board.json /etc/board.json
RUN /bin/config_generate

# /scripts = the lab's own helpers (baked in, and bind-mounted by the compose file for quick edits)
# /payload = optional: your own files, an empty mount point filled by the compose file (see docs/EXTENDING.md)
RUN mkdir -p /scripts /payload
COPY ./scripts/ /scripts/
RUN find /scripts -type f -name '*.sh' -exec chmod +x {} \;

EXPOSE 80
ENTRYPOINT ["/scripts/openwrt_entrypoint.sh"]
