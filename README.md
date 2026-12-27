**English** | [Русский](README.ru.md)

# Android TPROXY Gateway

A module for Magisk, KernelSU, and APatch that turns a rooted Android smartphone into an autonomous 24/7 LTE router powered by `sing-box` in `TPROXY` mode.

The module intercepts client traffic from the Wi-Fi hotspot and USB tethering, hides tethering from the mobile carrier, encrypts DNS queries, blocks ads across the entire network, and provides a local web monitoring dashboard.

## Features

* **Tethering stealth without kernel patches.** Client TCP and UDP traffic is redirected to the local `sing-box` instance via `TPROXY`. Outbound connections are opened on behalf of the phone itself, so packets leave with the native `TTL = 64` even on kernels without `xt_HL` support. Additionally, DUN APN and hardware tethering offload are disabled on startup.
* **Strict Kill-Switch (IPv4 and IPv6).** Direct `FORWARD` traffic to mobile interfaces is completely blocked. If `sing-box` stops or a client attempts to send a packet bypassing the proxy (including ICMP and IPv6), the traffic is dropped, preventing leaks with `TTL = 63`.
* **Full compatibility with a VPN on the phone itself.** By default, the gateway runs in `direct` mode and does not intercept the host's own traffic (`PROXY_SELF` and `routing_mark` are not used). Because of this, the module does not conflict with Android `netd` and lets you run any VPN client on the router (Amnezia, v2rayNG, NekoBox, WireGuard, etc.), automatically routing traffic from all connected devices through it.
* **Encrypted DNS and ad blocking.** Client queries to port 53 are intercepted and resolved via DoH (Quad9, Yandex, or Cloudflare of your choice) in `ipv4_only` mode with a local cache of 4096 entries. Ads are blocked using the local binary `adguard.srs` rule-set (`NXDOMAIN` + `reject`), and exceptions are configured via `whitelist.txt`.
* **MetaCubeXD web panel.** A management and real-time connection monitoring interface is available on the local network on port `9090`. A random password is generated during the first installation, and access to ports `9090` and `1053` from the mobile network and `tun+` is blocked by the firewall.
* **Autonomous 24/7 operation.** The `sing-box` process runs with a Go memory limit (`GOMEMLIMIT`) and protection against the Android OOM Killer (`oom_score_adj = -900`). A background `watchdog` monitors the process state, rotates logs, and automatically restores `iptables` rules if Android `netd` resets them.

## How It Works

```text
Clients (laptop, phone)
   │  Wi-Fi hotspot / USB tethering
   ▼
iptables (PREROUTING)
   ├─ port 53 (DNS) ──► nat DNS_LAN ──► sing-box dns-in (1053) ──► whitelist / adguard.srs ──► DoH
   ├─ TCP / UDP ──────► mangle TPROXY_LAN ──► sing-box tproxy (12345) ──► direct (TTL = 64)
   └─ everything else ► filter GW_FORWARD / GW_FORWARD6 ──► DROP (Kill-Switch)
   │
   ▼
Android network stack (netd) ──► [optional: VPN app on the router] ──► LTE (WAN)
```

Unlike all-in-one proxy toolkits such as `box_for_root`, this module intentionally does not intercept traffic from the smartphone itself (`OUTPUT`) and does not set `routing_mark` on outbound `sing-box` packets. On Android, `netd` routes outbound traffic via `ip rule` matching the lower bits of `fwmark`, so avoiding `routing_mark` prevents network dropouts and delivers stable operation over mobile data and local VPN tunnels.

## Requirements

* Root manager: **Magisk**, **KernelSU**, or **APatch**.
* CPU architecture: `arm64-v8a` or `armeabi-v7a`.
* **`xt_TPROXY`** support in the Android kernel (checked automatically during module installation).
* Termux and third-party packages are **not required**; all scripts are written for the system `/system/bin/sh`.

## Installation

1. Download the prebuilt `android-tproxy-gateway-vX.X.X-android-<arch>.zip` archive from the [Releases](https://github.com/Topalishro12/android-tproxy-gateway/releases) page. The release already bundles the latest `sing-box` binary, the `adguard.srs` database, and the static MetaCubeXD web panel files.
2. Open Magisk, KernelSU, or APatch, go to the Modules section, and select **Install from storage**.
3. During installation, check the terminal output: the installer will verify `xt_TPROXY` support and print the automatically generated **`CLASH_SECRET`** password for the web panel.
4. Reboot the device and enable the Wi-Fi hotspot or USB tethering.

> If you previously used manual TPROXY scripts or modules like `box_for_root` on the phone, disable them before installing to avoid port and `iptables` rule conflicts.

## Configuration

All user configs are stored in `/data/adb/tproxy-gateway/` and preserved across module updates.

### Main Options (`settings.conf`)

File: `/data/adb/tproxy-gateway/settings.conf`

| Variable | Default | Description |
| :--- | :--- | :--- |
| `TPROXY_PORT` | `12345` | Local TPROXY port for `sing-box` |
| `DNS_PORT` | `1053` | Local DNS interception port |
| `CLASH_PORT` | `9090` | MetaCubeXD web panel port (`clash_api`) |
| `CLASH_SECRET` | *(auto)* | Web panel access password |
| `DOH_PROVIDER` | `quad9` | DoH provider: `quad9`, `yandex`, or `cloudflare` |
| `ENABLE_KILLSWITCH` | `1` | Block direct `FORWARD` (IPv4/IPv6) bypassing TPROXY |
| `BLOCK_EXTERNAL_PORTS` | `1` | Block ports `9090` and `1053` from WAN and `tun+` |
| `GO_MEM_LIMIT` | `96MiB` | Memory limit for the Go runtime (`GOMEMLIMIT`) |
| `LOG_LEVEL` | `error` | `sing-box` log level |
| `LOG_MAX_KB` | `512` | Maximum log size in KB before trimming |
| `WATCHDOG_INTERVAL` | `30` | Interval for checking process and rule state (sec.) |

### Domain Whitelist (`whitelist.txt`)

File: `/data/adb/tproxy-gateway/whitelist.txt`

Specify one domain per line (comments with `#` are supported). Whitelist rules take priority over `adguard.srs` both during DNS resolution and during routing. By default, the list already includes `connectivitycheck.gstatic.com` (so Android clients do not display a no-internet warning) and Google Gemini domains.

After any change to `settings.conf` or `whitelist.txt`, apply the settings with the restart command:

```sh
su -c "/system/bin/sh /data/adb/modules/android-tproxy-gateway/scripts/router.sh start"
```

## MetaCubeXD Web Panel

Connect to the router's hotspot and open in your browser:

```text
http://<router_IP>:9090/ui
```

Enter the value of `CLASH_SECRET` from `/data/adb/tproxy-gateway/settings.conf` as the secret key. To view the current password on the phone, run:

```sh
su -c "grep CLASH_SECRET /data/adb/tproxy-gateway/settings.conf"
```

![MetaCubeXD Web Panel](images/MetaCubeXD.png)

## Terminal Management

The control script is located at `/data/adb/modules/android-tproxy-gateway/scripts/router.sh` (`root` required):

* `start` — regenerates `config.json` from `settings.conf` and `whitelist.txt`, validates the config, restarts `sing-box`, applies `iptables` rules, and starts `watchdog`.
* `stop` — stops `sing-box` and `watchdog`, and completely removes the created `iptables`/`ip6tables` chains and table `100` routing rules.
* `restart` — full stop and start of the gateway.
* `status` — prints process state, ports, and firewall rules.

## Verification and Stealth Checks

### From a Connected Client (Laptop / PC)

```bash
# 1. Kill-Switch check: ICMP does not go through TPROXY and must be blocked (100% loss)
ping -4 -c 2 -W 2 77.88.8.8

# 2. Working traffic check through TPROXY (should return HTTP 200)
curl -4 -I --max-time 5 https://example.com

# 3. IPv6 leak check (should print NO_IPV6_LEAK)
curl -6 -I --max-time 3 https://example.com || echo "NO_IPV6_LEAK"
```

### From the Router Phone (`root`)

```sh
# System stealth flags (expected output: 64, 0, 1)
cat /proc/sys/net/ipv4/ip_default_ttl
settings get global tether_dun_required
settings get global tether_offload_disabled

# Growing counters for TPROXY-intercepted traffic
iptables -w -t mangle -L -v -n | grep TPROXY

# Check that web panel and DNS ports are protected from the external network
iptables -w -S GW_INPUT
```

## Recommendations for 24/7 Operation

* **Battery protection.** If the phone is permanently connected to a charger, install the [ACC (Advanced Charging Controller)](https://github.com/VR-25/acc) module and limit the charge level to 40–60% to prevent battery swelling.
* **Hotspot auto-off.** In Android settings (*Network & internet -> Hotspot & tethering -> Wi-Fi hotspot*), disable the option that automatically turns off the hotspot when no devices are connected.

## FAQ and Diagnostics

**How do I route traffic from all connected devices through a VPN?**
Simply install and turn on any VPN client on the router phone itself. The module intercepts client traffic into `sing-box`, and outbound `sing-box` connections then flow through Android's system VPN tunnel. If you only need to proxy client devices, nothing special needs to be changed inside the VPN app.

**Clients have no internet access, even though the router itself does.**
Check whether your mobile carrier blocks Quad9 (`9.9.9.9`). Try changing `DOH_PROVIDER="quad9"` to `DOH_PROVIDER="yandex"` or `"cloudflare"` in `/data/adb/tproxy-gateway/settings.conf` and run `router.sh start`.

**A specific website or service won't open (for example, a built-in browser VPN).**
Open the **Connections** tab in the MetaCubeXD web panel and check for entries with `reject` status under the `adguard` rule. Add the needed domains to `/data/adb/tproxy-gateway/whitelist.txt` and restart the gateway.

**Where are the logs for troubleshooting?**
Logs are stored in `/data/adb/tproxy-gateway/logs/` (`sing-box.log` and `router.log`). To manually validate the generated configuration, run:

```sh
su -c "/data/adb/modules/android-tproxy-gateway/bin/sing-box check -c /data/adb/tproxy-gateway/config.json"
```

## Building

Release `.zip` builds are automated via GitHub Actions (`.github/workflows/release.yml`). When a new `v*` tag is pushed, the workflow automatically downloads the latest `sing-box` (`arm64`/`arm`) releases, `geosite-category-ads-all.srs` (`adguard.srs`), and the `MetaCubeXD` web interface, packages them together with the files in `module/`, and attaches the finished archive to the release.

## License

This project is licensed under the [MIT](LICENSE) License.

*Documentation and script refactoring were assisted by an AI assistant.*
