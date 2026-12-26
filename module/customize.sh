#!/system/bin/sh
# Android TPROXY Gateway - Magisk / KernelSU / APatch installer script
# Strictly POSIX /system/bin/sh (no bash arrays, no local).

SKIPUNZIP=0

MODID="android-tproxy-gateway"
DATA_DIR="/data/adb/tproxy-gateway"
CONF_FILE="$DATA_DIR/settings.conf"
WHITELIST_FILE="$DATA_DIR/whitelist.txt"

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

ui_print "********************************************"
ui_print "       Android TPROXY Gateway Installer     "
ui_print "********************************************"

if [ "$KSU" = "true" ]; then
  ui_print "- Environment: KernelSU (ver: $KSU_VER_CODE)"
elif [ "$APATCH" = "true" ]; then
  ui_print "- Environment: APatch (ver: $APATCH_VER_CODE)"
else
  ui_print "- Environment: Magisk (ver: $MAGISK_VER_CODE)"
fi

ui_print "- Device ABI: $ARCH"
case "$ARCH" in
  arm64|arm|x64|x86) ;;
  *) abort "! Unsupported architecture: $ARCH" ;;
esac

if [ ! -f "$MODPATH/bin/sing-box" ]; then
  ui_print "! Warning: bin/sing-box is not bundled in this zip."
fi
if [ ! -f "$MODPATH/rules/adguard.srs" ]; then
  ui_print "! Warning: rules/adguard.srs is not bundled in this zip."
fi
if [ ! -f "$MODPATH/ui/index.html" ]; then
  ui_print "! Warning: ui/ (MetaCubeXD) is not bundled in this zip."
fi

for _tool in ip iptables; do
  if ! command -v "$_tool" >/dev/null 2>&1; then
    ui_print "! Warning: '$_tool' not found in PATH."
  fi
done

mkdir -p "$DATA_DIR/run" "$DATA_DIR/logs"

# Проверка существующего settings.conf: миграция при отсутствии CLASH_SECRET или наличии устаревшего параметра метки
_legacy_mark_key="ROUTING""_MARK"
_need_fresh_conf=0
if [ ! -f "$CONF_FILE" ]; then
  _need_fresh_conf=1
else
  _existing_secret="$(grep '^CLASH_SECRET=' "$CONF_FILE" 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '"' | tr -d "'" | tr -d '[:space:]')"
  if [ -z "$_existing_secret" ] || grep -q "^${_legacy_mark_key}=" "$CONF_FILE" 2>/dev/null; then
    cp -f "$CONF_FILE" "${CONF_FILE}.old"
    ui_print "- Backed up old settings.conf to ${CONF_FILE}.old"
    _need_fresh_conf=1
  fi
fi

if [ "$_need_fresh_conf" = "1" ]; then
  cp -f "$MODPATH/config/settings.conf" "$CONF_FILE"
  CURRENT_SECRET="$(generate_secret)"
  sed -i "s|^CLASH_SECRET=.*|CLASH_SECRET=\"$CURRENT_SECRET\"|" "$CONF_FILE"
  ui_print "- Deployed clean settings.conf"
  ui_print "- Generated CLASH_SECRET: $CURRENT_SECRET"
else
  CURRENT_SECRET="$_existing_secret"
  ui_print "- Kept existing settings.conf"
fi

# Установка whitelist.txt (если ещё нет или в файле нет активных записей)
if [ ! -f "$WHITELIST_FILE" ] || ! grep -qE '^[[:space:]]*[^#[:space:]]' "$WHITELIST_FILE" 2>/dev/null; then
  cp -f "$MODPATH/config/whitelist.txt" "$WHITELIST_FILE"
  ui_print "- Installed default whitelist.txt (connectivitycheck + Gemini)"
else
  ui_print "- Kept existing whitelist.txt"
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm_recursive "$MODPATH/scripts" 0 0 0755 0755

if [ -f "$MODPATH/bin/sing-box" ]; then
  set_perm "$MODPATH/bin/sing-box" 0 0 0755
fi

chmod 0600 "$CONF_FILE" 2>/dev/null || true
chmod 0644 "$WHITELIST_FILE" 2>/dev/null || true

ui_print "--------------------------------------------"
ui_print "- Config dir  : $DATA_DIR"
ui_print "- MetaCubeXD  : http://<device-lan-ip>:9090/ui/"
ui_print "- CLASH_SECRET: $CURRENT_SECRET"
ui_print "--------------------------------------------"
