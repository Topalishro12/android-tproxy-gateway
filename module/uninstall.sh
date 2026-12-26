#!/system/bin/sh
# Android TPROXY Gateway - uninstall cleanup script

MODDIR="${0%/*}"
DATA_DIR="/data/adb/tproxy-gateway"
ROUTER_SH="$MODDIR/scripts/router.sh"

# Останавливаем watchdog, sing-box и очищаем правила iptables / ip rule
if [ -f "$ROUTER_SH" ]; then
  sh "$ROUTER_SH" stop >/dev/null 2>&1 || true
fi

# Удаляем рабочую директорию с логами, PID-файлами и конфигами
if [ -d "$DATA_DIR" ]; then
  rm -rf "$DATA_DIR"
fi

exit 0
