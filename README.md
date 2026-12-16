# openwrt-multiwan-lab

A self-contained **Docker lab for multi-WAN OpenWrt experiments**: one OpenWrt router container, any number of
simulated ISPs ("feeders", each with its own bandwidth limit, DHCP server and NAT), and an iperf3 server acting as
"the internet". Everything runs on one Linux host, no hardware needed.

```
                 wan1_net                       upstream_net
 openwrt-router ----------- feeder-wan1 (10/15 Mbit) ----+
        |         wan2_net                               +---- iperf-server
        +--------------- feeder-wan2 (20/30 Mbit) -------+
        +-- mgmt_net: LuCI at http://localhost:18080
```

Use it to measure throughput through a router with iperf3, to test routing or load-balancing setups against
realistic rate-limited uplinks, and to simulate outages and new uplinks at run time.

## Requirements
Linux host, Docker with the compose plugin, `sudo` (to load one kernel module: containers share the host kernel).

## Current limitation
Only one lab instance per Docker host is supported. Fixed container names, network subnets, the iperf server IP,
and the LuCI host port conflict between instances. The host helpers also search globally and could select or modify
the wrong lab. A different Compose project name alone is not sufficient. Check that the lab subnets do not overlap
with existing Docker networks, host routes, or VPN networks before starting.

## Quick start: speed test
```sh
sh docker/prepare_host.sh                                   # loads sch_tbf (the feeders' rate limiter)
docker compose -f docker/docker-compose.yml up -d --build
docker/speedtest.sh 10 10                                   # 10 connections, 10 seconds
```
It prints one line:
```
No of connections=10, time=10, upload speed=9.6Mbps, download speed=14.3Mbps
```
Upload = router -> iperf server, download = server -> router. A plain router sends its traffic through the uplink
with the lowest route metric, so you measure about **that feeder's limit** (10 up / 15 down by default).

Check that every uplink works (lease, gateway, reachability), and stop the lab:
```sh
docker compose -f docker/docker-compose.yml exec openwrt-router /scripts/lab_diag.sh
docker compose -f docker/docker-compose.yml down -v
```

## Change the lab while it runs
```sh
docker/wanctl.sh status                 # link state, blackhole flag, rate limits of every feeder
docker/wanctl.sh list                   # feeder names
docker/wanctl.sh rate feeder-wan1 5 5   # change a feeder's limits (up/down Mbit/s)
docker/wanctl.sh blackhole feeder-wan1  # outage: link stays up, traffic dropped      (docker/wanctl.sh restore feeder-wan1: undo)
docker/wanctl.sh linkdown feeder-wan1   # carrier loss
docker/wanctl.sh add 20 30              # plug in a NEW ISP: new network + feeder + a new DHCP-client port on the router
docker/wanctl.sh remove feeder-wan3
```
Feeder limits at start-up are set in `docker/docker-compose.yml` (`RATE_UP_MBIT`, `RATE_DOWN_MBIT`).

## Layout
```
docker/
  docker-compose.yml      router + 2 feeders + iperf server
  Dockerfile              router image (OpenWrt rootfs + iperf3 + LuCI)
  feeder.Dockerfile       feeder image (Alpine: dnsmasq, iptables, tc)
  board.json              router port layout (lan1..lan4 + wan)
  prepare_host.sh         loads the host kernel module(s) the lab needs
  speedtest.sh            run the iperf3 speed test from the host
  wanctl.sh               control the feeders from the host
scripts/                  lab internals, run inside the containers
  openwrt_entrypoint.sh   prepares the router ports and starts its services
  feeder_entrypoint.sh    one simulated ISP: DHCP + NAT + rate limit
  lab_wan.sh              turns a router NIC into a DHCP-client port
  lab_diag.sh             per-uplink health report
  test_openwrt_speedtest.sh   the iperf3 test itself (one result line on stdout)
payload/                  optional: empty folder for your own files (see docs/EXTENDING.md)
docs/EXTENDING.md
```

## How it behaves
* Each feeder is a `/24` network; the router gets its address from the feeder's DHCP server, with that feeder as gateway.
* Uplink ports on the router are interfaces named `wan_<device>`, each with a different route metric (10, 20, ...).
* LAN ports `lan1`..`lan4` are dummy devices (there is no LAN side in the lab).
* The router can be reached for configuration through LuCI (http://localhost:18080) or `docker compose ... exec openwrt-router sh`.

## Troubleshooting
* `cannot reach iperf3 server`: the speed test already waits up to 60 s after start-up. If it still fails, run
  `docker compose -f docker/docker-compose.yml exec openwrt-router /scripts/lab_diag.sh`: its "per uplink" section shows
  whether the lease, the gateway or the path to the iperf server is the broken part.
* LuCI shows "Bad Gateway" at login: run `lab_diag.sh` and look at the "LuCI (rpcd + uhttpd)" section.
* No lease on an uplink: `docker compose -f docker/docker-compose.yml exec openwrt-router logread | grep -i udhcpc`, and `docker logs feeder-wan1`.
* Ping or iperf to `172.31.0.10` fails although `lab_diag.sh` shows leases: look at `ip route` in the router. A
  `default via 172.29.0.1` line (Docker's route via the host) must not exist; only `metric 10/20` defaults should.
  `lab_diag.sh` warns about it. (Fix for a running container: `ip route del default via 172.29.0.1`.)
* `lab_diag.sh` shows `FAIL gateway`: the feeder is down or on the wrong network.
* The rate limit has no effect: `sch_tbf` is missing on the host (`sh docker/prepare_host.sh`).
* Container names differ on your setup (compose prefixes them when a service has no `container_name`): the host
  scripts also accept compose service names (`ROUTER=openwrt-router IPERF=iperf-server`).
* Do not use `docker network disconnect` to simulate outages (the NIC vanishes): use `wanctl.sh blackhole|linkdown`.

## TODO: parallel lab support

| Area | Required change |
| --- | --- |
| Compose identity | Use a unique project name and project-scoped container names per lab. |
| Networks and iperf | Allocate non-overlapping subnets and an iperf IP per lab; propagate the WAN prefix and target IP to all components. |
| LuCI | Allocate a distinct host port per lab or disable port publishing. |
| Host helpers | Scope container and feeder lookups and operations to the selected project; reject ambiguous matches. |
| Dynamic feeders | Use project-scoped names and labels, handle allocation races, and clean up resources safely, including after failures. |
| Validation | Test concurrent startup, speed tests, feeder operations, and independent teardown on one host. |