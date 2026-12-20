#!/bin/sh
# ============================================================
#  luci-app-tspu-test - установка на OpenWrt 23.05/24.x (opkg)
#  и 25.x (apk). Скрипт сам определяет менеджер пакетов, ищет
#  подходящий пакет в своей папке или скачивает фиксированный
#  ассет релиза и проверяет SHA-256 по SHA256SUMS.txt.
#
#  Использование: положите рядом install.sh и пакет (.ipk или .apk)
#  и SHA256SUMS.txt, затем:  sh install.sh
#  Без пакета скрипт скачает его из GitHub Releases (нужен интернет).
# ============================================================
[ "$(id -u)" = "0" ] || { echo "Запустите от root"; exit 1; }

REPO="https://github.com/saitkul/tspu-class-test/releases/latest/download"
PKG="luci-app-tspu-test"
VER="3.1"
ARCH="aarch64_cortex-a53"
IPK_NAME="${PKG}_${VER}_${ARCH}.ipk"
APK_NAME="${PKG}-${VER}.apk"
SUMS_NAME="SHA256SUMS.txt"
DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)

# --- 1. Определить менеджер пакетов (command -v даёт полный путь) ---
PKG_MGR=""
if command -v opkg >/dev/null 2>&1; then
    PKG_MGR="opkg"
elif command -v apk >/dev/null 2>&1; then
    PKG_MGR="apk"
fi

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" | awk '{print $NF}'
    else
        return 1
    fi
}

# verify_pkg <файл пакета> <файл сумм>
# Строки SHA256SUMS.txt: "<hex>  dist/имя.ipk" (префикс каталога допускается).
verify_pkg() {
    _pkg=$1
    _sums=$2
    _base=$(basename "$_pkg")
    if [ ! -s "$_sums" ]; then
        echo "Нет файла контрольных сумм: $_sums" >&2
        return 1
    fi
    _want=$(tr -d '\r' < "$_sums" | awk -v b="$_base" '
        { n = $2; sub(/^\*/, "", n); sub(/^.*\//, "", n); if (n == b) { print $1; exit } }')
    if [ -z "$_want" ]; then
        echo "В $_sums нет строки для $_base" >&2
        return 1
    fi
    _got=$(sha256_of "$_pkg") || {
        echo "Нет sha256sum/openssl - проверить пакет нечем" >&2
        return 1
    }
    if [ "$_got" != "$_want" ]; then
        echo "SHA-256 НЕ СОВПАЛ для $_base" >&2
        echo "  ожидалось: $_want" >&2
        echo "  получено:  $_got" >&2
        return 1
    fi
    echo "SHA-256: OK ($_base)"
}

# --- 2. Найти пакет: фиксированное имя рядом или в /tmp ---
find_pkg() {
    for f in "$DIR/$IPK_NAME" "$DIR/$APK_NAME" "/tmp/$IPK_NAME" "/tmp/$APK_NAME" \
             "$DIR"/luci-app-tspu-test*.ipk "$DIR"/luci-app-tspu-test*.apk \
             /tmp/$PKG*.ipk /tmp/$PKG*.apk; do
        [ -f "$f" ] && { echo "$f"; return 0; }
    done
    return 1
}

PKG_FILE=$(find_pkg)
DOWNLOADED=0

if [ -z "$PKG_FILE" ]; then
    if [ "$PKG_MGR" = "apk" ]; then
        NAME="$APK_NAME"
    else
        NAME="$IPK_NAME"
    fi
    URL="$REPO/$NAME"
    echo "Пакета рядом нет. Скачиваю $NAME из Releases..."
    curl -fL -o "/tmp/$NAME" "$URL" || { echo "Скачивание не удалось"; exit 1; }
    PKG_FILE="/tmp/$NAME"
    DOWNLOADED=1
fi

# --- 3. Проверка SHA-256 ---
SUMS_FILE=""
for f in "$DIR/$SUMS_NAME" "/tmp/$SUMS_NAME"; do
    [ -s "$f" ] && { SUMS_FILE="$f"; break; }
done
if [ -z "$SUMS_FILE" ] && [ "$DOWNLOADED" = "1" ]; then
    echo "Скачиваю контрольные суммы $SUMS_NAME..."
    if curl -fsSL -o "/tmp/$SUMS_NAME" "$REPO/$SUMS_NAME"; then
        SUMS_FILE="/tmp/$SUMS_NAME"
    else
        echo "Не удалось скачать $SUMS_NAME - установка остановлена" >&2
        echo "(нельзя проверить целостность скачанного пакета)" >&2
        exit 1
    fi
fi
if [ -n "$SUMS_FILE" ]; then
    verify_pkg "$PKG_FILE" "$SUMS_FILE" || {
        echo "Пакет не установлен: проверка целостности не пройдена." >&2
        exit 1
    }
else
    echo "ПРЕДУПРЕЖДЕНИЕ: $SUMS_NAME рядом нет - SHA-256 не проверена." >&2
    echo "Для локальной установки положите $SUMS_NAME в одну папку с пакетом." >&2
fi

# --- 4. Установка ---
case "$PKG_MGR" in
    opkg)
        opkg install --force-reinstall "$PKG_FILE"
        ;;
    apk)
        # apk-tools 3.x не знает --force-reinstall; повторный `apk add`
        # того же файла сам переустанавливает пакет. Локальный файл вне
        # репозитория требует --force-non-repository.
        apk add --allow-untrusted --force-non-repository "$PKG_FILE"
        ;;
    *)
        echo "Не найден ни opkg, ни apk. Установите пакет вручную:" >&2
        echo "  opkg install /tmp/$IPK_NAME     (OpenWrt 23.05/24.x)" >&2
        echo "  apk add --allow-untrusted --force-non-repository /tmp/$APK_NAME   (OpenWrt 25.x)" >&2
        exit 1
        ;;
esac

# --- 5. Сброс кэша LuCI, перечитание ACL и ГАРАНТИРОВАННАЯ деавторизация ---
rm -f /tmp/luci-indexcache* 2>/dev/null
rm -rf /tmp/luci-modulecache/ 2>/dev/null
/etc/init.d/rpcd reload 2>/dev/null
# уничтожить ВСЕ сессии LuCI через ubus (как выход из LuCI): мгновенно и
# синхронно, без рестарта rpcd и без гонки с логином - панель сразу просит свежий вход
ok=0
for sid in $(ubus call session list 2>/dev/null | grep -oE '"[^"]+"' | tr -d '"'); do
	ubus call session destroy '{"ubus_rpc_session":"'"$sid"'"}' >/dev/null 2>&1 && ok=1
done
[ "$ok" = "1" ] || /etc/init.d/rpcd restart 2>/dev/null

echo
echo "Установлено. Сессии панели LuCI завершены - войдите заново"
echo "(обязательная деавторизация после установки luci-приложения)."
echo "После входа: LuCI -> Службы -> TSPU test."
echo "Требуется установленный Zapret2 в /opt/zapret2 (с blockcheck2.sh) и curl."
