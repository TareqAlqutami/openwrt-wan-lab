# Using your own scripts in the router (optional)

The lab on its own is a plain router. To try your own configuration scripts you do not need to rebuild anything:

## 1. The `/payload` mount
```sh
PAYLOAD_DIR=/path/to/my-scripts docker compose -f docker/docker-compose.yml up -d --build
docker compose -f docker/docker-compose.yml exec openwrt-router ls /payload
```
`PAYLOAD_DIR` (default `./payload`, empty) is mounted **read-only at `/payload`** in the router. Edit the files on
the host and run them in the router. A script invoked directly needs its executable bit set; alternatively invoke it
with `sh /payload/script.sh`.

## 2. The `lab-init.sh` hook
If `/payload/lab-init.sh` exists, the router entrypoint **sources** it once per container start, after the lab has
prepared the network ports and before the services start. By then the router has:

* dummy LAN ports named after `/etc/board.json` (`lan1`..`lan4`),
* one DHCP-client interface `wan_<device>` per feeder NIC, each with its own route metric,
* no Docker addresses or default routes on those NICs.

The hook is sourced by the privileged router entrypoint, so it runs as root in that shell and can affect startup
(including aborting it). Treat the payload as trusted code. The hook itself does not need an executable bit.

## 3. Extra compose settings
Use an override file rather than editing `docker/docker-compose.yml`:
```yaml
# my-override.yml
services:
  openwrt-router:
    environment:
      MY_SETTING: "1"
    build:
      args:
        EXTRA_PACKAGES: "tcpdump"      # apk packages to add to the router image
```
```sh
docker compose -f docker/docker-compose.yml -f my-override.yml up -d --build
```

### Using this repository as a submodule

Keep the lab generic and put private policy, scripts, and Compose overrides in the consuming repository. For example,
set `PAYLOAD_DIR` to an absolute path for the private scripts directory, then pass the submodule's
`docker/docker-compose.yml` and the private override file to Compose. In that override, use `build.args.EXTRA_PACKAGES`
for packages that should be baked into the router image (for example, `mwan3` if it is available from the configured
OpenWrt package repositories). Keep custom runtime scripts in the payload instead. Do not commit credentials or
private scripts into this repository's `payload/` directory.

Both router and feeder containers are privileged and share the host kernel. Use this lab only on a trusted,
disposable Linux host/CI runner; a payload hook is effectively root-level code.
