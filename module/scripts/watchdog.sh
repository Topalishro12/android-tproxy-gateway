#!/system/bin/sh
# Android TPROXY Gateway - watchdog daemon
# Strictly POSIX /system/bin/sh (no bash arrays, no local).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODDIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DATA_DIR="/data/adb/tproxy-gateway"
RUN_DIR="$DATA_DIR/run"
LOG_DIR="$DATA_DIR/logs"

CONF_FILE="$DATA_DIR/settings.conf"
DEFAULT_CONF="$MODDIR/config/settings.conf"
ROUTER_SH="$SCRIPT_DIR/router.sh"
SINGBOX_PID="$RUN_DIR/sing-box.pid"
WATCHDOG_PID="$RUN_DIR/watchdog.pid"
LOG_FILE="$LOG_DIR/watchdog.log"
ROUTER_LOG="$LOG_DIR/router.log"
SINGBOX_LOG="$LOG_DIR/sing-box.log"

mkdir -p "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true

log() {
  printf '%s [watchdog] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG_FILE" 2>/dev/null || true
}

load_config() {
  WATCHDOG_INTERVAL="30"
  LOG_MAX_KB="512"
  if [ -f "$CONF_FILE" ]; then
    . "$CONF_FILE"
  elif [ -f "$DEFAULT_CONF" ]; then
    . "$DEFAULT_CONF"
  fi
}

rotate_log() {
  _file="$1"
  _max_kb="${LOG_MAX_KB:-512}"
  [ -f "$_file" ] || return 0
  _size_kb="$(du -k "$_file" 2>/dev/null | awk '{print $1}')"
  case "$_size_kb" in
    ''|*[!0-9]*) return 0 ;;
  esac
  if [ "$_size_kb" -gt "$_max_kb" ]; then
    tail -n 200 "$_file" > "${_file}.tmp" 2>/dev/null && mv -f "${_file}.tmp" "$_file" 2>/dev/null || true
  fi
}

singbox_alive() {
  [ -f "$SINGBOX_PID" ] || return 1
  _pid="$(cat "$SINGBOX_PID" 2>/dev/null)"
  case "$_pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  kill -0 "$_pid" 2>/dev/null || return 1
  if [ -r "/proc/$_pid/cmdline" ]; then
    tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null | grep -q "sing-box" || return 1
  fi
  return 0
}

tproxy_chain_exists() {
  _ipt="iptables"
  if iptables -w 1 -L -n >/dev/null 2>&1; then
    _ipt="iptables -w 10"
  fi
  $_ipt -t mangle -S TPROXY_LAN >/dev/null 2>&1 || return 1
  $_ipt -t mangle -S PREROUTING 2>/dev/null | grep -q "TPROXY_LAN" || return 1
  return 0
}

# Защита от повторного запуска
if [ -f "$WATCHDOG_PID" ]; then
  _old="$(cat "$WATCHDOG_PID" 2>/dev/null)"
  case "$_old" in
    ''|*[!0-9]*) ;;
    *)
      if [ "$_old" != "$$" ] && kill -0 "$_old" 2>/dev/null; then
        if tr '\000' ' ' < "/proc/$_old/cmdline" 2>/dev/null | grep -q "watchdog.sh"; then
          exit 0
        fi
      fi
      ;;
  esac
fi

printf '%s\n' "$$" > "$WATCHDOG_PID"
trap 'rm -f "$WATCHDOG_PID"; log "Watchdog stopped."; exit 0' TERM INT EXIT

load_config
log "Watchdog started (PID $$, interval=${WATCHDOG_INTERVAL}s)"

while true; do
  sleep "${WATCHDOG_INTERVAL:-30}"
  load_config

  rotate_log "$LOG_FILE"
  rotate_log "$ROUTER_LOG"
  rotate_log "$SINGBOX_LOG"

  if ! singbox_alive; then
    log "ALERT: sing-box is down; restarting via router.sh start"
    sh "$ROUTER_SH" start >> "$LOG_FILE" 2>&1 || log "ERROR: router.sh start failed"
    continue
  fi

  if ! tproxy_chain_exists; then
    log "ALERT: TPROXY_LAN missing in mangle (reset by netd); restoring rules via router.sh start"
    sh "$ROUTER_SH" start >> "$LOG_FILE" 2>&1 || log "ERROR: router.sh start failed"
  fi
done
