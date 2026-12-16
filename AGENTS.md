# AGENTS.md - openwrt-multiwan-lab

Docker lab: 1 OpenWrt router (`openwrt-router`), N feeders (simulated ISPs: DHCP + NAT + `tc tbf` rate limit),
1 iperf3 server. Purpose: iperf3 speed tests through a router and experiments with multiple uplinks.
Users may add their own files through the `/payload` mount (`PAYLOAD_DIR`) and the optional `/payload/lab-init.sh`
hook (docs/EXTENDING.md). Keep this repository free of any particular multi-WAN solution.

Layout: `docker/` (compose, Dockerfiles, board.json, `prepare_host.sh`, `speedtest.sh`, `wanctl.sh`),
`scripts/` (run inside the containers), `payload/` (empty mount point), `docs/`.

Rules and lessons
* POSIX `sh` (BusyBox ash); check scripts with `dash -n`.
* Router NICs are found by address (Docker's ethN order is unstable); host scripts find containers by name or compose service.
* Feeder networks must not be `internal: true` (Docker drops DHCP broadcasts there).
* netifd's default DHCP client-id is malformed in the container, so `lab_wan.sh` sets `clientid=01<MAC>`; it also
  removes Docker's address and default route from the uplink NICs and gives each a distinct metric.
* Docker puts a metric-0 default route via the HOST on one NIC (the management NIC). The entrypoint deletes ALL
  default routes before netifd starts; otherwise it beats the uplinks (metric 10, 20, ...) and nothing reaches the
  iperf network. `lab_diag.sh` warns when a default route has no metric.
* The router has no init system: the entrypoint starts logd, ubusd, netifd, rpcd, fw4, procd, uhttpd by hand.
* Outages: `wanctl.sh blackhole|linkdown`, never `docker network disconnect`.
* Speed test contract: `scripts/test_openwrt_speedtest.sh <ip> [connections=10] [seconds=10]` prints exactly one
  stdout line `No of connections=N, time=T, upload speed=XMbps, download speed=YMbps` (receiver-side iperf3 JSON),
  logs on stderr, exit 1 and no line on failure.