#!/system/bin/sh
# Android TPROXY Gateway - late_start service
# Strictly POSIX /system/bin/sh (no bash arrays, no local).

MODDIR="${0%/*}"
DATA_DIR="/data/adb/tproxy-gateway"
ROUTER_SH="$MODDIR/scripts/router.sh"
LOG_FILE="$DATA_DIR/logs/service.log"

mkdir -p "$DATA_DIR/logs" "$DATA_DIR/run" 2>/dev/null

log_msg() {
  printf '%s [service] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$LOG_FILE" 2>/dev/null
}

if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
  exit 0
fi

(
  while [ "$(getprop sys.boot_completed)" != "1" ]; do
    sleep 2
  done

  sleep 10

  # На Android default-маршруты живут в таблицах интерфейсов, а не в main
  _tries=0
  while [ "$_tries" -lt 30 ]; do
    if ip route show table all 2>/dev/null | grep -q '^default'; then
      break
    fi
    _tries=$((_tries + 1))
    sleep 2
  done

  if [ ! -f "$ROUTER_SH" ]; then
    log_msg "ERROR: router.sh not found at $ROUTER_SH"
    exit 1
  fi

  log_msg "Starting android-tproxy-gateway..."
  sh "$ROUTER_SH" start >> "$LOG_FILE" 2>&1
  _rc=$?
  log_msg "router.sh start exited with code $_rc"
) &

exit 0
