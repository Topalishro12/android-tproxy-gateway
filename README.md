# android-tproxy-gateway

Универсальный модуль для **Magisk / KernelSU / APatch**, превращающий рутованный Android-смартфон в автономный 24/7 LTE-роутер на базе **`sing-box`** в режиме **`TPROXY`** (работает без внешнего прокси-сервера и без `routing_mark`).

---

## Что делает модуль

- Перехватывает **только клиентский трафик** в `mangle PREROUTING` (`TPROXY_LAN`) и перенаправляет DNS клиентов в `nat PREROUTING` (`DNS_LAN`) — исходящие пакеты самого смартфона и `sing-box` идут штатно через `netd` (`fwmark 0x0/0xffff`).
- Автоматически генерирует `/data/adb/tproxy-gateway/config.json` при каждом `router.sh start`, проверяет его через `sing-box check`, перезапускает `sing-box` с `GOMEMLIMIT="$GO_MEM_LIMIT"` и выставляет `oom_score_adj = -900`.
- Шифрованный **DoH** (`quad9` / `yandex` / `cloudflare`), `strategy: "ipv4_only"`, `cache_capacity: 4096`.
- Блокировка рекламы через бинарный **`adguard.srs`** (`NXDOMAIN` в DNS, `reject` в `route`) с приоритетом **`whitelist.txt`** выше `adguard`.
- Встроенная веб-панель **MetaCubeXD** на `0.0.0.0:9090/ui/` с 16-символьным `CLASH_SECRET`.
- Kill-Switch (`GW_FORWARD` / `GW_FORWARD6`) и блокировка внешних подключений к `CLASH_PORT` и `DNS_PORT` (`GW_INPUT` / `GW_INPUT6`) для `ccmni+ rmnet+ seth_lte+ wwan+ pdp+` (плюс `tun+` для `GW_INPUT*`) и динамически найденных `default`-интерфейсов из `ip route show table all`.
- Сторожевой скрипт `watchdog.sh`: проверяет живость `sing-box`, наличие цепочки `TPROXY_LAN` в `mangle` (восстанавливает после сброса `netd`) и размер логов (`LOG_MAX_KB`).

---

## `settings.conf`

Расположение: `/data/adb/tproxy-gateway/settings.conf`.

| Переменная | По умолчанию | Описание |
| --- | --- | --- |
| `TPROXY_PORT` | `"12345"` | Порт `tproxy` на `127.0.0.1`. |
| `DNS_PORT` | `"1053"` | Порт `dns-in` на `0.0.0.0`. |
| `CLASH_PORT` | `"9090"` | Порт `clash_api` / MetaCubeXD. |
| `CLASH_SECRET` | `""` | Случайный 16-символьный пароль (генерируется в `customize.sh`). |
| `DOH_PROVIDER` | `"quad9"` | `quad9` \| `yandex` \| `cloudflare`. |
| `ENABLE_KILLSWITCH` | `"1"` | `1` — включить `GW_FORWARD` / `GW_FORWARD6` (`DROP` на WAN). |
| `BLOCK_EXTERNAL_PORTS` | `"1"` | `1` — включить `GW_INPUT` / `GW_INPUT6` (`DROP` `CLASH_PORT`, `DNS_PORT` с WAN и `tun+`). |
| `GO_MEM_LIMIT` | `"96MiB"` | Лимит памяти `GOMEMLIMIT` для `sing-box`. |
| `LOG_LEVEL` | `"error"` | Уровень логирования `sing-box`. |
| `LOG_MAX_KB` | `"512"` | Максимальный размер логов перед обрезкой (КБ). |
| `WATCHDOG_INTERVAL` | `"30"` | Интервал проверок `watchdog.sh` (сек.). |

---

## `whitelist.txt`

По умолчанию включает `connectivitycheck.gstatic.com` и домены Google Gemini / AI Studio (`gemini.google.com`, `aistudio.google.com`, `generativelanguage.googleapis.com` и др.).

---

## Управление

```bash
ROUTER=/data/adb/modules/android-tproxy-gateway/scripts/router.sh

su -c "sh $ROUTER start"     # Генерация config.json, check, перезапуск sing-box, правила, watchdog
su -c "sh $ROUTER stop"      # Остановка процессов, удаление всех цепочек и ip rule table 100
su -c "sh $ROUTER restart"   # Полный перезапуск
su -c "sh $ROUTER status"    # Статус процессов, oom_score_adj, WAN, цепочек и хвост лога
```

---

## Лицензия

[MIT](LICENSE)
