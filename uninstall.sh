#!/bin/sh
# ============================================================
#  luci-app-tspu-test - полное удаление (в т.ч. после install.sh)
#  Останавливает идущий тест (Zapret2 возвращается), снимает пакет
#  и чистит временные файлы.
# ============================================================
[ "$(id -u)" = "0" ] || { echo "Запустите от root"; exit 1; }

# Остановить ВСЕ фоновые инструменты приложения (ревью 3.3.0: uninstall
# оставлял живыми канарейку/прод/валидатор/ttcore и ytsniff)
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test validate stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test prod stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test canary stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test yt stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test monitor stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test transport stop >/dev/null 2>&1
# Портативная замена pkill -f: на части сборок BusyBox pgrep есть, а pkill
# нет (сам проект документировал это в CLI). Скан /proc, свой PID пропускаем.
kill_by_pattern() {
    for c in /proc/[0-9]*/cmdline; do
        P=${c%/cmdline}; P=${P##*/}
        [ "$P" = "$$" ] && continue
        grep -qa "$1" "$c" 2>/dev/null || continue
        kill "$P" 2>/dev/null
    done
}
kill_by_pattern 'ytsniff'
kill_by_pattern 'blockcheck2.sh'
kill_by_pattern '_diag'
kill_by_pattern '_video'
# Вернуть Zapret2, если его остановил НАШ инструмент (флаг .was от Теста/
# Валидатора/Подбора); если Zapret2 был выключен пользователем до нас —
# не трогаем, печатаем подсказку
if ! pgrep nfqws2 >/dev/null 2>&1; then
    if [ -f /tmp/tspu_test.was ]; then
        /etc/init.d/zapret2 start >/dev/null 2>&1
        echo "Zapret2 возвращён (был остановлен нашим инструментом)."
    else
        echo "Zapret2 не запущен (так и было). Запуск вручную: /etc/init.d/zapret2 start"
    fi
fi
# Снять GGC-ремап: uci-записи address с нашими семействами googlevideo
for A in $(uci -q get dhcp.@dnsmasq[0].address 2>/dev/null); do
    case "$A" in *googlevideo.com*) uci -q del_list dhcp.@dnsmasq[0].address="$A" ;; esac
done
uci -q commit dhcp 2>/dev/null
/etc/init.d/dnsmasq restart >/dev/null 2>&1

# Снять пакет через менеджер, если он был установлен им
if command -v opkg >/dev/null 2>&1 && opkg list-installed 2>/dev/null | grep -q luci-app-tspu-test; then
    opkg remove luci-app-tspu-test
elif command -v apk >/dev/null 2>&1 && apk list --installed 2>/dev/null | grep -q luci-app-tspu-test; then
    apk del luci-app-tspu-test
fi

# Файлы приложения (на случай ручной установки)
rm -f /usr/bin/tspu-test
rm -f /usr/share/luci/menu.d/luci-app-tspu-test.json
rm -f /usr/share/rpcd/acl.d/luci-app-tspu-test.json
rm -f /usr/lib/lua/luci/controller/tspu-test.lua
rm -rf /usr/lib/lua/luci/view/tspu-test
rm -f /www/luci-static/resources/view/tspu-test/test.js 2>/dev/null
rm -rf /usr/share/luci/htdocs/luci-static/resources/view/tspu-test 2>/dev/null

# Временные файлы теста: wildcard по НАШЕМУ namespace (синхронно с POSTRM
# пакета). Поимённый список пропускал новые файлы video/diag/monitor/device.
rm -f /tmp/tspu_* /tmp/class_* /tmp/list_stage1.txt /tmp/zapret2.backup.*
rm -rf /tmp/ttcore
rm -rf /usr/share/tspu-test

/etc/init.d/rpcd reload 2>/dev/null

echo "luci-app-tspu-test удалён. Файлы Zapret2 и ZeroBlock не затронуты."
