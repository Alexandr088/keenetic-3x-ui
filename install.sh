#!/bin/sh
# keenetic-3x-ui — установка/обновление официального 3x-ui
# (https://github.com/MHSanaei/3x-ui) на роутеры Keenetic с Entware.
#
# Скрипт всегда тянет свежий официальный релиз напрямую с GitHub —
# бинарники 3x-ui в этом репозитории не хранятся и не модифицируются.
#
# Использование:
#   curl -fsSL https://raw.githubusercontent.com/Alexandr088/keenetic-3x-ui/main/install.sh | sh
#
# Поддерживаемые архитектуры: aarch64 (Keenetic Ultra и аналоги на том же SoC).
#
# Переопределяемые переменные окружения:
#   XUI_INSTALL_PREFIX  — где лежат данные панели (по умолчанию /opt/etc/x-ui)
#   XUI_BIN_PATH        — куда ставить бинарник (по умолчанию /opt/sbin/x-ui)
#   XUI_INIT_SCRIPT     — путь init.d-скрипта (по умолчанию /opt/etc/init.d/S95x-ui)
#   XUI_SKIP_START=1    — установить, но не запускать сервис (для тестов)

set -e

# Тайм-ауты на все сетевые запросы: домашний интернет-канал бывает нестабилен
# (наблюдались зависания без ответа на десятки минут) — лучше упасть с понятной
# ошибкой и дать перезапустить скрипт, чем висеть бесконечно.
CURL_OPTS="--connect-timeout 15 --max-time 120"

REPO="MHSanaei/3x-ui"
PREFIX="${XUI_INSTALL_PREFIX:-/opt/etc/x-ui}"
BIN_PATH="${XUI_BIN_PATH:-/opt/sbin/x-ui}"
INIT_SCRIPT="${XUI_INIT_SCRIPT:-/opt/etc/init.d/S95x-ui}"
BIN_DIR="$PREFIX/bin"

log() { echo "[keenetic-3x-ui] $*"; }
die() { echo "[keenetic-3x-ui] ОШИБКА: $*" >&2; exit 1; }

# --- 1. проверки окружения ---------------------------------------------------

[ -d /opt/etc ] || die "Entware не найден (нет /opt/etc). Установите Entware: https://help.keenetic.com/hc/ru/articles/360021214160"
command -v opkg >/dev/null 2>&1 || die "opkg не найден — это не Entware-окружение"

ARCH="$(uname -m)"
case "$ARCH" in
  aarch64) RELEASE_ARCH="arm64" ;;
  *) die "Архитектура '$ARCH' пока не поддерживается (сейчас только aarch64)" ;;
esac

# --- 2. зависимости -----------------------------------------------------------

if [ ! -x /opt/bin/curl ]; then
  log "Ставлю curl через opkg..."
  opkg update
  opkg install curl
fi
CURL="$(command -v curl)"
[ -x "$CURL" ] || die "curl не найден и не установился"

if ! command -v xray >/dev/null 2>&1; then
  log "Ставлю xray-core через opkg..."
  opkg update
  opkg install xray-core
fi
XRAY_BIN="$(command -v xray)"
[ -n "$XRAY_BIN" ] || die "xray-core не установился"

# --- 3. скачиваем последний официальный релиз x-ui ----------------------------

log "Ищу последний релиз $REPO..."
LATEST_JSON="$($CURL -sL $CURL_OPTS "https://api.github.com/repos/$REPO/releases/latest")" \
  || die "не удалось обратиться к GitHub API (нет сети или таймаут) — попробуйте ещё раз"
TAG="$(echo "$LATEST_JSON" | grep '"tag_name"' | head -1 | cut -d'"' -f4)"
[ -n "$TAG" ] || die "не удалось узнать последнюю версию через GitHub API"
log "Последняя версия: $TAG"

ASSET_URL="https://github.com/$REPO/releases/download/$TAG/x-ui-linux-${RELEASE_ARCH}.tar.gz"
TMPDIR="/tmp/x-ui-install.$$"
mkdir -p "$TMPDIR"
trap 'rm -rf "$TMPDIR"' EXIT

log "Скачиваю $ASSET_URL ..."
$CURL -sL $CURL_OPTS -o "$TMPDIR/x-ui.tar.gz" "$ASSET_URL" \
  || die "скачивание не удалось (сеть/таймаут) — попробуйте перезапустить установку"
[ -s "$TMPDIR/x-ui.tar.gz" ] || die "скачанный файл пустой — проверьте интернет/DNS"

tar xzf "$TMPDIR/x-ui.tar.gz" -C "$TMPDIR" || die "не удалось распаковать архив"
[ -f "$TMPDIR/x-ui/x-ui" ] || die "в архиве не найден бинарник x-ui — формат релиза изменился?"

# --- 4. новая установка или обновление существующей? --------------------------

FRESH_INSTALL=1
[ -f "$PREFIX/x-ui.db" ] && FRESH_INSTALL=0

if [ -x "$INIT_SCRIPT" ]; then
  log "Останавливаю текущий сервис..."
  "$INIT_SCRIPT" stop || true
fi

# --- 5. раскладываем файлы -----------------------------------------------------

mkdir -p "$BIN_DIR"
cp "$TMPDIR/x-ui/x-ui" "$BIN_PATH"
chmod 755 "$BIN_PATH"

# Geo-базы — ТОЛЬКО из релизного архива. Панель при первом старте иногда сама
# пытается их обновить и может оставить битые/усечённые файлы (наблюдалось на
# практике) — подкладываем целые заранее, чтобы это не аукнулось при первом запуске.
for f in geoip.dat geoip_IR.dat geoip_RU.dat geosite.dat geosite_IR.dat geosite_RU.dat; do
  [ -f "$TMPDIR/x-ui/bin/$f" ] && cp "$TMPDIR/x-ui/bin/$f" "$BIN_DIR/$f"
done

# Симлинк на системный xray (ставится/обновляется через opkg, отдельно от панели).
# Панель ищет xray строго по имени bin/xray-linux-<arch>, без поиска в $PATH.
ln -sf "$XRAY_BIN" "$BIN_DIR/xray-linux-${RELEASE_ARCH}"

# --- 6. init.d-скрипт -----------------------------------------------------------

cat > "$INIT_SCRIPT" <<EOF
#!/bin/sh
ENABLED=yes
PROCS=x-ui
DESC="3X-UI Panel"
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
PIDFILE=/opt/var/run/x-ui.pid
WORKDIR="$PREFIX"
export XUI_DB_FOLDER="\$WORKDIR"
export XUI_BIN_FOLDER="\$WORKDIR/bin"
export XRAY_LOCATION_ASSET="\$WORKDIR/bin"
start() {
    [ "\$ENABLED" != "yes" ] && return 8
    echo -n "Starting \$DESC... "
    if [ -n "\$(pidof \$PROCS)" ]; then
        echo "already running."
        return 0
    fi
    cd "\$WORKDIR"
    $BIN_PATH >/dev/null 2>&1 &
    echo \$! > "\$PIDFILE"
    COUNTER=0
    LIMIT=10
    while [ -z "\$(pidof \$PROCS)" -a "\$COUNTER" -le "\$LIMIT" ]; do
        sleep 1
        COUNTER=\$((COUNTER + 1))
    done
    if [ -z "\$(pidof \$PROCS)" ]; then
        echo "failed."
        rm -f "\$PIDFILE"
        logger "Failed to start \$DESC"
        return 255
    else
        echo "done."
        logger "Started \$DESC"
        return 0
    fi
}
stop() {
    echo -n "Stopping \$DESC... "
    if [ -z "\$(pidof \$PROCS)" ]; then
        echo "not running."
        rm -f "\$PIDFILE"
        return 0
    fi
    killall \$PROCS 2>/dev/null
    COUNTER=0
    LIMIT=10
    while [ -n "\$(pidof \$PROCS)" -a "\$COUNTER" -le "\$LIMIT" ]; do
        sleep 1
        COUNTER=\$((COUNTER + 1))
    done
    if [ -n "\$(pidof \$PROCS)" ]; then
        killall -9 \$PROCS 2>/dev/null
        sleep 1
    fi
    rm -f "\$PIDFILE"
    echo "done."
    logger "Stopped \$DESC"
    return 0
}
check() {
    if [ -n "\$(pidof \$PROCS)" ]; then
        echo "\$DESC is running."
        return 0
    else
        echo "\$DESC is not running."
        return 1
    fi
}
restart() {
    stop
    sleep 1
    start
}
case "\$1" in
    start) start ;;
    stop) stop ;;
    restart) restart ;;
    check|status) check ;;
    *) echo "Usage: \$0 {start|stop|restart|check|status}"; exit 1 ;;
esac
EOF
chmod 755 "$INIT_SCRIPT"

# --- 7. для свежей установки — случайные логин/пароль (как у оригинального 3x-ui) --

rand_str() {
  head -c 32 /dev/urandom 2>/dev/null | tr -dc 'a-zA-Z0-9' | head -c "${1:-12}"
}

if [ "$FRESH_INSTALL" = "1" ]; then
  RAND_USER="admin_$(rand_str 6)"
  RAND_PASS="$(rand_str 16)"
  log "Свежая установка — задаю случайные логин/пароль..."
  cd "$PREFIX"
  XUI_DB_FOLDER="$PREFIX" "$BIN_PATH" setting -username "$RAND_USER" -password "$RAND_PASS" >/dev/null 2>&1 || true
  {
    echo "username=$RAND_USER"
    echo "password=$RAND_PASS"
    echo "generated_at=$(date 2>/dev/null || echo unknown)"
  } > "$PREFIX/install-result.env"
  chmod 600 "$PREFIX/install-result.env"
fi

# --- 8. запуск -----------------------------------------------------------------

if [ "${XUI_SKIP_START:-0}" != "1" ]; then
  log "Запускаю панель..."
  if [ "$FRESH_INSTALL" != "1" ]; then
    log "Обновляю схему БД (migrate)..."
    XUI_DB_FOLDER="$PREFIX" "$BIN_PATH" migrate >/dev/null 2>&1 || true
  fi
  "$INIT_SCRIPT" start
  sleep 2
  "$INIT_SCRIPT" check || log "Панель не поднялась с первого раза — проверьте вручную: $INIT_SCRIPT check"
else
  log "XUI_SKIP_START=1 — сервис установлен, но не запущен."
fi

# --- 9. итог ---------------------------------------------------------------------

log ""
log "Готово. Версия: $TAG"
log "Данные панели: $PREFIX"
log "Бинарник:      $BIN_PATH"
log "Init-скрипт:   $INIT_SCRIPT"
log ""
if [ "$FRESH_INSTALL" = "1" ]; then
  log "Логин панели:  $RAND_USER"
  log "Пароль панели: $RAND_PASS"
  log "(сохранено в $PREFIX/install-result.env, смените после первого входа)"
else
  log "Обнаружена существующая база — логин и настройки сохранены без изменений."
fi
log ""
log "Панель слушает порт из настроек (по умолчанию 2053), сменить можно в самой панели."
