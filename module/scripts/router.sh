#!/system/bin/sh
# Android TPROXY Gateway - core router controller
# Strictly POSIX /system/bin/sh (no bash arrays, no local).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODDIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DATA_DIR="/data/adb/tproxy-gateway"
RUN_DIR="$DATA_DIR/run"
LOG_DIR="$DATA_DIR/logs"

CONF_FILE="$DATA_DIR/settings.conf"
DEFAULT_CONF="$MODDIR/config/settings.conf"
WHITELIST_FILE="$DATA_DIR/whitelist.txt"
DEFAULT_WHITELIST="$MODDIR/config/whitelist.txt"
SINGBOX_CONFIG="$DATA_DIR/config.json"

SINGBOX_BIN="$MODDIR/bin/sing-box"
ADGUARD_SRS="$MODDIR/rules/adguard.srs"
UI_DIR="$MODDIR/ui"

SINGBOX_PID="$RUN_DIR/sing-box.pid"
WATCHDOG_PID="$RUN_DIR/watchdog.pid"
LOG_FILE="$LOG_DIR/router.log"
SINGBOX_LOG="$LOG_DIR/sing-box.log"

WAN_PREFIXES="ccmni+ rmnet+ seth_lte+ wwan+ pdp+"
CHAIN_TPROXY="TPROXY_LAN"
CHAIN_DNS="DNS_LAN"
CHAIN_FWD="GW_FORWARD"
CHAIN_FWD6="GW_FORWARD6"
CHAIN_IN="GW_INPUT"
CHAIN_IN6="GW_INPUT6"

TABLE_ID="100"
BYPASS_CIDRS="0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4"

load_config() {
  TPROXY_PORT="12345"
  DNS_PORT="1053"
  CLASH_PORT="9090"
  CLASH_SECRET=""
  DOH_PROVIDER="quad9"
  ENABLE_KILLSWITCH="1"
  BLOCK_EXTERNAL_PORTS="1"
  GO_MEM_LIMIT="96MiB"
  LOG_LEVEL="error"
  LOG_MAX_KB="512"
  WATCHDOG_INTERVAL="30"

  if [ -f "$CONF_FILE" ]; then
    . "$CONF_FILE"
  elif [ -f "$DEFAULT_CONF" ]; then
    . "$DEFAULT_CONF"
  fi
}

ensure_dirs() {
  mkdir -p "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true
}

log() {
  ensure_dirs
  _msg="$(printf '%s [router] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1")"
  printf '%s\n' "$_msg"
  printf '%s\n' "$_msg" >> "$LOG_FILE" 2>/dev/null || true
}

generate_secret() {
  _sec=""
  if [ -r /dev/urandom ]; then
    _sec="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 16)"
  fi
  if [ "${#_sec}" -lt 16 ] && command -v sha256sum >/dev/null 2>&1; then
    _sec="$(printf '%s-%s' "$(date +%s 2>/dev/null)" "$$" | sha256sum | cut -c1-16)"
  fi
  if [ "${#_sec}" -lt 16 ]; then
    _sec="gw$(date +%s 2>/dev/null)$$0123456789"
    _sec="$(printf '%s' "$_sec" | cut -c1-16)"
  fi
  printf '%s' "$_sec"
}

ensure_clash_secret() {
  if [ -n "$CLASH_SECRET" ]; then
    return 0
  fi
  CLASH_SECRET="$(generate_secret)"
  if [ -f "$CONF_FILE" ]; then
    if grep -q '^CLASH_SECRET=' "$CONF_FILE" 2>/dev/null; then
      sed -i "s|^CLASH_SECRET=.*|CLASH_SECRET=\"$CLASH_SECRET\"|" "$CONF_FILE" 2>/dev/null || true
    else
      printf '\nCLASH_SECRET="%s"\n' "$CLASH_SECRET" >> "$CONF_FILE" 2>/dev/null || true
    fi
  fi
  log "Generated missing CLASH_SECRET and saved to $CONF_FILE"
}

init_ipt() {
  IPT="iptables"
  IP6T="ip6tables"
  if command -v iptables >/dev/null 2>&1; then
    if iptables -w 1 -L -n >/dev/null 2>&1; then
      IPT="iptables -w 100"
    fi
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    if ip6tables -w 1 -L -n >/dev/null 2>&1; then
      IP6T="ip6tables -w 100"
    fi
  fi
}

pid_is_alive() {
  _pidfile="$1"
  _needle="$2"
  [ -f "$_pidfile" ] || return 1
  _pid="$(cat "$_pidfile" 2>/dev/null)"
  case "$_pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  kill -0 "$_pid" 2>/dev/null || return 1
  if [ -n "$_needle" ] && [ -r "/proc/$_pid/cmdline" ]; then
    if ! tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null | grep -q "$_needle"; then
      return 1
    fi
  fi
  return 0
}

stop_pidfile() {
  _pidfile="$1"
  _needle="$2"
  if pid_is_alive "$_pidfile" "$_needle"; then
    _pid="$(cat "$_pidfile" 2>/dev/null)"
    kill -TERM "$_pid" 2>/dev/null || true
    _i=0
    while [ "$_i" -lt 10 ] && kill -0 "$_pid" 2>/dev/null; do
      sleep 1
      _i=$((_i + 1))
    done
    if kill -0 "$_pid" 2>/dev/null; then
      kill -KILL "$_pid" 2>/dev/null || true
    fi
  fi
  rm -f "$_pidfile" 2>/dev/null || true
}

# Динамическое определение активных WAN-интерфейсов по всем таблицам маршрутизации Android
get_dynamic_wan_ifaces() {
  ip route show table all 2>/dev/null | grep '^default' | \
    awk '{for (i=1; i<=NF; i++) if ($i == "dev") print $(i+1)}' | sort -u
}

# Базовые мобильные префиксы + любые отличающиеся активные default-интерфейсы
build_wan_list() {
  _result="$WAN_PREFIXES"
  _dyn="$(get_dynamic_wan_ifaces)"
  for _if in $_dyn; do
    case "$_if" in
      ''|lo|dummy*|ccmni*|rmnet*|seth_lte*|wwan*|pdp*|tun*) ;;
      *) _result="$_result $_if" ;;
    esac
  done
  printf '%s\n' "$_result"
}

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

append_json_item() {
  _existing="$1"
  _item="$(json_escape "$2")"
  if [ -z "$_existing" ]; then
    printf '"%s"' "$_item"
  else
    printf '%s, "%s"' "$_existing" "$_item"
  fi
}

parse_whitelist_domains() {
  WL_DOMAINS=""
  _wl_src="$WHITELIST_FILE"
  if [ ! -f "$_wl_src" ] && [ -f "$DEFAULT_WHITELIST" ]; then
    _wl_src="$DEFAULT_WHITELIST"
  fi
  [ -f "$_wl_src" ] || return 0

  while IFS= read -r _raw || [ -n "$_raw" ]; do
    _line="$(printf '%s' "$_raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    case "$_line" in
      ''|'#'*) continue ;;
    esac
    WL_DOMAINS="$(append_json_item "$WL_DOMAINS" "$_line")"
  done < "$_wl_src"
}

resolve_doh_provider() {
  case "$DOH_PROVIDER" in
    quad9)
      DOH_SERVER="dns.quad9.net"
      DOH_BOOTSTRAP="9.9.9.9"
      ;;
    yandex)
      DOH_SERVER="common.dot.dns.yandex.net"
      DOH_BOOTSTRAP="77.88.8.8"
      ;;
    cloudflare)
      DOH_SERVER="cloudflare-dns.com"
      DOH_BOOTSTRAP="1.1.1.1"
      ;;
    *)
      log "WARN: Unknown DOH_PROVIDER='$DOH_PROVIDER', using quad9."
      DOH_SERVER="dns.quad9.net"
      DOH_BOOTSTRAP="9.9.9.9"
      ;;
  esac
}

# Генерация /data/adb/tproxy-gateway/config.json
generate_config() {
  ensure_dirs
  ensure_clash_secret
  parse_whitelist_domains
  resolve_doh_provider

  _tmp="${SINGBOX_CONFIG}.tmp"
  _esc_secret="$(json_escape "$CLASH_SECRET")"
  _esc_ui="$(json_escape "$UI_DIR")"
  _esc_log="$(json_escape "$SINGBOX_LOG")"
  _esc_adg="$(json_escape "$ADGUARD_SRS")"

  _has_adguard=0
  if [ -f "$ADGUARD_SRS" ]; then
    _has_adguard=1
  else
    log "WARN: $ADGUARD_SRS not found; adguard rule-set skipped."
  fi

  # Сборка dns.rules: whitelist строго ВЫШЕ adguard
  _dns_rules=""
  if [ -n "$WL_DOMAINS" ]; then
    _dns_rules='      {
        "domain_suffix": ['"$WL_DOMAINS"'],
        "action": "route",
        "server": "doh"
      }'
  fi
  if [ "$_has_adguard" = "1" ]; then
    if [ -n "$_dns_rules" ]; then
      _dns_rules="${_dns_rules},
"
    fi
    _dns_rules="${_dns_rules}"'      {
        "rule_set": ["adguard"],
        "action": "predefined",
        "rcode": "NXDOMAIN"
      }'
  fi

  # Сборка route.rule_set
  _route_rs=""
  if [ "$_has_adguard" = "1" ]; then
    _route_rs='      {
        "type": "local",
        "tag": "adguard",
        "format": "binary",
        "path": "'"$_esc_adg"'"
      }'
  fi

  # Сборка route.rules: dns-in -> sniff -> protocol:dns -> whitelist -> adguard
  _route_wl=""
  if [ -n "$WL_DOMAINS" ]; then
    _route_wl=',
      {
        "domain_suffix": ['"$WL_DOMAINS"'],
        "outbound": "direct"
      }'
  fi
  _route_adg=""
  if [ "$_has_adguard" = "1" ]; then
    _route_adg=',
      {
        "rule_set": ["adguard"],
        "action": "reject"
      }'
  fi

  cat > "$_tmp" <<EOF
{
  "log": {
    "level": "$LOG_LEVEL",
    "output": "$_esc_log",
    "timestamp": true
  },
  "dns": {
    "servers": [
      {
        "tag": "doh",
        "type": "https",
        "server": "$DOH_SERVER",
        "server_port": 443,
        "path": "/dns-query",
        "domain_resolver": "bootstrap"
      },
      {
        "tag": "bootstrap",
        "type": "udp",
        "server": "$DOH_BOOTSTRAP"
      }
    ],
    "rules": [
$_dns_rules
    ],
    "final": "doh",
    "strategy": "ipv4_only",
    "cache_capacity": 4096
  },
  "inbounds": [
    {
      "type": "tproxy",
      "tag": "tproxy-in",
      "listen": "127.0.0.1",
      "listen_port": $TPROXY_PORT
    },
    {
      "type": "direct",
      "tag": "dns-in",
      "listen": "0.0.0.0",
      "listen_port": $DNS_PORT
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "default_domain_resolver": "doh",
    "rule_set": [
$_route_rs
    ],
    "rules": [
      {
        "inbound": ["dns-in"],
        "action": "hijack-dns"
      },
      {
        "action": "sniff"
      },
      {
        "protocol": "dns",
        "action": "hijack-dns"
      }${_route_wl}${_route_adg}
    ],
    "final": "direct"
  },
  "experimental": {
    "clash_api": {
      "external_controller": "0.0.0.0:$CLASH_PORT",
      "external_ui": "$_esc_ui",
      "secret": "$_esc_secret",
      "default_mode": "rule"
    }
  }
}
EOF

  mv -f "$_tmp" "$SINGBOX_CONFIG"
  chmod 0600 "$SINGBOX_CONFIG" 2>/dev/null || true
  log "Generated $SINGBOX_CONFIG (DoH=$DOH_PROVIDER, AdGuard=$_has_adguard)"
}

apply_system_tweaks() {
  if command -v settings >/dev/null 2>&1; then
    settings put global tether_dun_required 0 >/dev/null 2>&1 || true
    settings put global tether_offload_disabled 1 >/dev/null 2>&1 || true
  fi
  sysctl -w net.ipv4.ip_default_ttl=64 >/dev/null 2>&1 || \
    echo 64 > /proc/sys/net/ipv4/ip_default_ttl 2>/dev/null || true

  if [ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]; then
    if grep -qw "bbr" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
      sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null 2>&1 || true
    else
      sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null 2>&1 || true
    fi
  fi
}

cleanup_firewall() {
  init_ipt

  # mangle TPROXY_LAN
  while $IPT -t mangle -D PREROUTING -j "$CHAIN_TPROXY" >/dev/null 2>&1; do :; done
  $IPT -t mangle -F "$CHAIN_TPROXY" >/dev/null 2>&1 || true
  $IPT -t mangle -X "$CHAIN_TPROXY" >/dev/null 2>&1 || true

  # nat DNS_LAN
  while $IPT -t nat -D PREROUTING -j "$CHAIN_DNS" >/dev/null 2>&1; do :; done
  $IPT -t nat -F "$CHAIN_DNS" >/dev/null 2>&1 || true
  $IPT -t nat -X "$CHAIN_DNS" >/dev/null 2>&1 || true

  # filter GW_FORWARD / GW_INPUT (IPv4)
  while $IPT -t filter -D FORWARD -j "$CHAIN_FWD" >/dev/null 2>&1; do :; done
  $IPT -t filter -F "$CHAIN_FWD" >/dev/null 2>&1 || true
  $IPT -t filter -X "$CHAIN_FWD" >/dev/null 2>&1 || true

  while $IPT -t filter -D INPUT -j "$CHAIN_IN" >/dev/null 2>&1; do :; done
  $IPT -t filter -F "$CHAIN_IN" >/dev/null 2>&1 || true
  $IPT -t filter -X "$CHAIN_IN" >/dev/null 2>&1 || true

  # filter GW_FORWARD6 / GW_INPUT6 (IPv6)
  if command -v ip6tables >/dev/null 2>&1; then
    while $IP6T -t filter -D FORWARD -j "$CHAIN_FWD6" >/dev/null 2>&1; do :; done
    $IP6T -t filter -F "$CHAIN_FWD6" >/dev/null 2>&1 || true
    $IP6T -t filter -X "$CHAIN_FWD6" >/dev/null 2>&1 || true

    while $IP6T -t filter -D INPUT -j "$CHAIN_IN6" >/dev/null 2>&1; do :; done
    $IP6T -t filter -F "$CHAIN_IN6" >/dev/null 2>&1 || true
    $IP6T -t filter -X "$CHAIN_IN6" >/dev/null 2>&1 || true
  fi

  # Policy routing table 100
  while ip -4 rule del fwmark 0x1 lookup "$TABLE_ID" >/dev/null 2>&1; do :; done
  ip -4 route flush table "$TABLE_ID" >/dev/null 2>&1 || true
}

apply_firewall() {
  init_ipt
  cleanup_firewall

  _wan_list="$(build_wan_list)"
  _wan_and_tun="$_wan_list tun+"
  log "Applying firewall (WAN: $_wan_list)"

  # ip rule / ip route (table 100)
  ip -4 rule add fwmark 0x1 lookup "$TABLE_ID" pref 100
  ip -4 route replace local default dev lo table "$TABLE_ID"

  # mangle TPROXY_LAN
  $IPT -t mangle -N "$CHAIN_TPROXY"
  $IPT -t mangle -A "$CHAIN_TPROXY" -i lo -j RETURN
  for _if in $_wan_and_tun; do
    $IPT -t mangle -A "$CHAIN_TPROXY" -i "$_if" -j RETURN
  done
  for _cidr in $BYPASS_CIDRS; do
    $IPT -t mangle -A "$CHAIN_TPROXY" -d "$_cidr" -j RETURN
  done
  $IPT -t mangle -A "$CHAIN_TPROXY" -p udp --dport 53 -j RETURN
  $IPT -t mangle -A "$CHAIN_TPROXY" -p tcp --dport 53 -j RETURN
  $IPT -t mangle -A "$CHAIN_TPROXY" -p tcp -j TPROXY --on-port "$TPROXY_PORT" --on-ip 127.0.0.1 --tproxy-mark 0x1/0x1
  $IPT -t mangle -A "$CHAIN_TPROXY" -p udp -j TPROXY --on-port "$TPROXY_PORT" --on-ip 127.0.0.1 --tproxy-mark 0x1/0x1
  $IPT -t mangle -I PREROUTING 1 -j "$CHAIN_TPROXY"

  # nat DNS_LAN
  $IPT -t nat -N "$CHAIN_DNS"
  $IPT -t nat -A "$CHAIN_DNS" -i lo -j RETURN
  for _if in $_wan_and_tun; do
    $IPT -t nat -A "$CHAIN_DNS" -i "$_if" -j RETURN
  done
  $IPT -t nat -A "$CHAIN_DNS" -p udp --dport 53 -j REDIRECT --to-ports "$DNS_PORT"
  $IPT -t nat -A "$CHAIN_DNS" -p tcp --dport 53 -j REDIRECT --to-ports "$DNS_PORT"
  $IPT -t nat -I PREROUTING 1 -j "$CHAIN_DNS"

  # filter GW_FORWARD / GW_FORWARD6 (Kill-Switch)
  if [ "$ENABLE_KILLSWITCH" = "1" ]; then
    $IPT -t filter -N "$CHAIN_FWD"
    for _if in $_wan_list; do
      $IPT -t filter -A "$CHAIN_FWD" -o "$_if" -j DROP
    done
    $IPT -t filter -I FORWARD 1 -j "$CHAIN_FWD"

    if command -v ip6tables >/dev/null 2>&1; then
      $IP6T -t filter -N "$CHAIN_FWD6"
      for _if in $_wan_list; do
        $IP6T -t filter -A "$CHAIN_FWD6" -o "$_if" -j DROP
      done
      $IP6T -t filter -I FORWARD 1 -j "$CHAIN_FWD6"
    fi
  fi

  # filter GW_INPUT / GW_INPUT6 (block external access to CLASH_PORT and DNS_PORT)
  if [ "$BLOCK_EXTERNAL_PORTS" = "1" ]; then
    $IPT -t filter -N "$CHAIN_IN"
    for _if in $_wan_and_tun; do
      $IPT -t filter -A "$CHAIN_IN" -i "$_if" -p tcp --dport "$CLASH_PORT" -j DROP
      $IPT -t filter -A "$CHAIN_IN" -i "$_if" -p udp --dport "$CLASH_PORT" -j DROP
      $IPT -t filter -A "$CHAIN_IN" -i "$_if" -p tcp --dport "$DNS_PORT" -j DROP
      $IPT -t filter -A "$CHAIN_IN" -i "$_if" -p udp --dport "$DNS_PORT" -j DROP
    done
    $IPT -t filter -I INPUT 1 -j "$CHAIN_IN"

    if command -v ip6tables >/dev/null 2>&1; then
      $IP6T -t filter -N "$CHAIN_IN6"
      for _if in $_wan_and_tun; do
        $IP6T -t filter -A "$CHAIN_IN6" -i "$_if" -p tcp --dport "$CLASH_PORT" -j DROP
        $IP6T -t filter -A "$CHAIN_IN6" -i "$_if" -p udp --dport "$CLASH_PORT" -j DROP
        $IP6T -t filter -A "$CHAIN_IN6" -i "$_if" -p tcp --dport "$DNS_PORT" -j DROP
        $IP6T -t filter -A "$CHAIN_IN6" -i "$_if" -p udp --dport "$DNS_PORT" -j DROP
      done
      $IP6T -t filter -I INPUT 1 -j "$CHAIN_IN6"
    fi
  fi
}

check_config() {
  if [ ! -x "$SINGBOX_BIN" ]; then
    log "ERROR: sing-box binary missing or not executable: $SINGBOX_BIN"
    return 1
  fi
  if ! GOMEMLIMIT="$GO_MEM_LIMIT" "$SINGBOX_BIN" check -c "$SINGBOX_CONFIG" -D "$DATA_DIR" >> "$LOG_FILE" 2>&1; then
    log "ERROR: sing-box check failed. See $LOG_FILE"
    return 1
  fi
  log "sing-box check passed."
  return 0
}

restart_singbox_process() {
  # Всегда останавливаем старый процесс sing-box перед запуском нового
  stop_pidfile "$SINGBOX_PID" "sing-box"

  GOMEMLIMIT="$GO_MEM_LIMIT" nohup "$SINGBOX_BIN" run -c "$SINGBOX_CONFIG" -D "$DATA_DIR" </dev/null >/dev/null 2>>"$LOG_FILE" &
  _pid=$!
  printf '%s\n' "$_pid" > "$SINGBOX_PID"
  sleep 2

  if ! pid_is_alive "$SINGBOX_PID" "sing-box"; then
    log "ERROR: sing-box exited prematurely. Check $SINGBOX_LOG and $LOG_FILE"
    rm -f "$SINGBOX_PID"
    return 1
  fi

  if [ -w "/proc/$_pid/oom_score_adj" ]; then
    echo -900 > "/proc/$_pid/oom_score_adj" 2>/dev/null || true
  fi

  log "sing-box started (PID $_pid, GOMEMLIMIT=$GO_MEM_LIMIT, oom_score_adj=$(cat "/proc/$_pid/oom_score_adj" 2>/dev/null || echo n/a))."
  return 0
}

start_watchdog() {
  [ -f "$SCRIPT_DIR/watchdog.sh" ] || return 0
  if pid_is_alive "$WATCHDOG_PID" "watchdog.sh"; then
    return 0
  fi
  nohup sh "$SCRIPT_DIR/watchdog.sh" </dev/null >/dev/null 2>&1 &
  log "watchdog started (PID $!)."
}

cmd_start() {
  ensure_dirs
  generate_config
  if ! check_config; then
    return 1
  fi
  apply_system_tweaks
  if ! restart_singbox_process; then
    return 1
  fi
  apply_firewall
  start_watchdog
  log "Gateway is UP."
}

cmd_stop() {
  ensure_dirs
  log "Stopping gateway..."
  stop_pidfile "$WATCHDOG_PID" "watchdog.sh"
  stop_pidfile "$SINGBOX_PID" "sing-box"
  cleanup_firewall
  log "Gateway is DOWN."
}

cmd_status() {
  init_ipt
  printf '=== Android TPROXY Gateway Status ===\n'
  if pid_is_alive "$SINGBOX_PID" "sing-box"; then
    _p="$(cat "$SINGBOX_PID")"
    printf 'sing-box   : RUNNING (PID %s, oom_score_adj=%s)\n' "$_p" "$(cat "/proc/$_p/oom_score_adj" 2>/dev/null || echo n/a)"
  else
    printf 'sing-box   : STOPPED\n'
  fi
  if pid_is_alive "$WATCHDOG_PID" "watchdog.sh"; then
    printf 'watchdog   : RUNNING (PID %s)\n' "$(cat "$WATCHDOG_PID")"
  else
    printf 'watchdog   : STOPPED\n'
  fi
  printf 'WAN list   : %s\n' "$(build_wan_list)"
  printf 'Ports      : TPROXY=%s, DNS=%s, CLASH=%s\n' "$TPROXY_PORT" "$DNS_PORT" "$CLASH_PORT"
  printf 'DoH / AdG  : provider=%s, adguard.srs=%s\n' "$DOH_PROVIDER" "$( [ -f "$ADGUARD_SRS" ] && echo present || echo missing )"
  printf '\n--- ip -4 rule ---\n'
  ip -4 rule show 2>/dev/null | grep -E "fwmark|lookup $TABLE_ID" || printf '(none)\n'
  printf '\n--- mangle TPROXY_LAN ---\n'
  $IPT -t mangle -S "$CHAIN_TPROXY" 2>/dev/null || printf '(missing)\n'
  printf '\n--- nat DNS_LAN ---\n'
  $IPT -t nat -S "$CHAIN_DNS" 2>/dev/null || printf '(missing)\n'
  printf '\n--- filter GW_FORWARD ---\n'
  $IPT -t filter -S "$CHAIN_FWD" 2>/dev/null || printf '(inactive)\n'
  printf '\n--- filter GW_INPUT ---\n'
  $IPT -t filter -S "$CHAIN_IN" 2>/dev/null | head -n 10 || printf '(inactive)\n'
  printf '\n--- recent log ---\n'
  if [ -f "$LOG_FILE" ]; then
    tail -n 10 "$LOG_FILE"
  else
    printf '(no log yet)\n'
  fi
}

load_config

case "${1:-}" in
  start)   cmd_start ;;
  stop)    cmd_stop ;;
  restart) cmd_stop; sleep 1; cmd_start ;;
  status)  cmd_status ;;
  *)
    printf 'Usage: %s {start|stop|restart|status}\n' "$0"
    exit 1
    ;;
esac
