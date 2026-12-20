#!/bin/bash
# ============================================================
#  Сборка .apk для OpenWrt 25.x (apk-tools 3) командой `apk mkpkg`.
#
#  Зачем: .apk НЕЛЬЗЯ собрать вручную через tar. apk-tools 3 использует
#  формат ADB и ругается: "file format is invalid or inconsistent".
#  Пакет делает только `apk mkpkg`.
#
#  Использование:
#    ./build_apk.sh <КАТАЛОГ_ФАЙЛОВ> [КАТАЛОГ_РЕЗУЛЬТАТА]
#
#  КАТАЛОГ_ФАЙЛОВ - дерево так, как оно ляжет на роутер, например:
#    <КАТАЛОГ_ФАЙЛОВ>/usr/bin/tspu-test
#    <КАТАЛОГ_ФАЙЛОВ>/usr/lib/lua/luci/controller/tspu-test.lua
#    <КАТАЛОГ_ФАЙЛОВ>/usr/lib/lua/luci/view/tspu-test/test.htm
#    <КАТАЛОГ_ФАЙЛОВ>/usr/share/luci/menu.d/luci-app-tspu-test.json
#    <КАТАЛОГ_ФАЙЛОВ>/usr/share/rpcd/acl.d/luci-app-tspu-test.json
#
#  Параметры (переменные окружения, у всех есть значения по умолчанию):
#    PKG=luci-app-tspu-test      имя пакета
#    VERSION=3.1                 версия в формате X.Y.Z или X.Y.Z-rN
#    ARCH=aarch64_cortex-a53     архитектура пакета (в пакете ELF-бинарники
#                                utlscurl/ytsniff, поэтому НЕ noarch!)
#    DEPENDS="libc luci-base curl"   зависимости ОДНОЙ строкой через пробел
#    LICENSE=MIT
#    DESCRIPTION="..."           описание
#    APK=apk                     путь к apk-tools 3.x (проверьте: apk --version -> 3.x)
#    PRE_DEINSTALL_CMD="/usr/bin/tspu-test stop"   что выполнить перед удалением
#    POST_DEINSTALL_CMD="rm -f /tmp/tspu_test.* ..."  что выполнить после удаления
#    PRE_DEINSTALL_FILE=...      готовый скрипт pre-deinstall (приоритетнее CMD)
#    POST_DEINSTALL_FILE=...     готовый скрипт post-deinstall (приоритетнее CMD)
#
#  Требования: Linux или WSL, apk-tools 3.x (статическая сборка), tar, unshare.
#  Собирать нужно в Linux-файловой системе (в WSL, например, в /tmp),
#  не на диске Windows: иначе режимы файлов теряются.
#
#  Установка на роутер 25.x:
#    scp пакет.apk root@<роутер>:/tmp/
#    apk add --allow-untrusted --force-non-repository /tmp/пакет.apk
#  Проверка пакета без роутера:  apk adbdump пакет.apk
# ============================================================
set -e

SRC="${1:?Укажите каталог с файлами пакета: ./build_apk.sh <КАТАЛОГ_ФАЙЛОВ> [КАТАЛОГ_РЕЗУЛЬТАТА]}"
OUTDIR="${2:-./build}"

PKG="${PKG:-luci-app-tspu-test}"
VERSION="${VERSION:-3.1}"
ARCH="${ARCH:-aarch64_cortex-a53}"
DEPENDS="${DEPENDS:-libc luci-base curl}"
LICENSE="${LICENSE:-MIT}"
DESCRIPTION="${DESCRIPTION:-TSPU test - определение класса ТСПУ провайдера для Zapret2: тест механик, генератор и валидатор стратегий, подбор под реальные узлы YouTube, транспортная диагностика, GGC-live-монитор, профили отпечатков и проверка устройств. Версия 3.1.}"
APK="${APK:-apk}"
PRE_DEINSTALL_CMD="${PRE_DEINSTALL_CMD:-/usr/bin/tspu-test stop}"
POST_DEINSTALL_CMD="${POST_DEINSTALL_CMD:-rm -f /tmp/tspu_test.pid /tmp/tspu_test.status /tmp/tspu_test_run.log /tmp/class_test.log /tmp/class_test.log.short /tmp/class_report.awk /tmp/class_report.txt /tmp/list_stage1.txt /tmp/class_runner.sh}"

[ -d "$SRC" ] || { echo "Нет каталога: $SRC" >&2; exit 1; }
command -v "$APK" >/dev/null 2>&1 || { echo "Не найден apk ($APK). Нужен apk-tools 3.x." >&2; exit 1; }
"$APK" --version 2>&1 | grep -q 'apk-tools 3' || { echo "Нужен apk-tools 3.x, а у вас: $("$APK" --version 2>&1 | head -1)" >&2; exit 1; }
unshare -r true 2>/dev/null || { echo "Нужен 'unshare -r' (user namespaces недоступны)." >&2; exit 1; }

mkdir -p "$OUTDIR"
OUTDIR="$(cd "$OUTDIR" && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/data" "$W/scripts"
cp -r "$SRC/." "$W/data/"

# 1. CRLF -> LF только в текстовых файлах: по расширению или по строке #! в начале.
#    Бинарники sed не трогает: он ломает ELF.
while IFS= read -r -d '' f; do
	case "$f" in
		*.sh|*.js|*.json|*.lua|*.htm|*.html|*.css|*.uc|*.txt|*.md) sed -i 's/\r$//' "$f" ;;
		*) [ "$(head -c2 "$f")" = "#!" ] && sed -i 's/\r$//' "$f" ;;
	esac
done < <(find "$W/data" -type f -print0)

# 1b. Версия: в исходниках она хранится плейсхолдером @APP_VERSION@ и
#     подставляется при сборке (так же, как в build.py для ipk). Без этого
#     .apk унёс бы на роутер литерал «@APP_VERSION@» в CLI и заголовках LuCI.
for f in \
	usr/bin/tspu-test \
	usr/share/tspu-test/version \
	usr/lib/lua/luci/view/tspu-test/test.htm \
	usr/lib/lua/luci/view/tspu-test/device.htm
do
	[ -f "$W/data/$f" ] || continue
	sed -i "s/@APP_VERSION@/$VERSION/g" "$W/data/$f"
done

# 2. Права: каталоги 755, файлы 644, исполняемые (скрипты с #! и ELF-бинарники) 755.
#    Раньше ELF (utlscurl/ytsniff) оставались 0644: на роутере они есть, но
#    запуск `/usr/bin/utlscurl` падал с Permission denied, и uTLS-ветки молча
#    откатывались на обычный curl. Определяем ELF по magic 7f 45 4c 46.
find "$W/data" -type d -exec chmod 755 {} +
find "$W/data" -type f -exec chmod 644 {} +
while IFS= read -r -d '' f; do
	if [ "$(head -c2 "$f")" = "#!" ] || \
	   [ "$(head -c4 "$f" | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; then
		chmod 755 "$f"
	fi
done < <(find "$W/data" -type f -print0)

# 3. Скрипты установки. При ОБНОВЛЕНИИ apk запускает только post-upgrade нового пакета
#    (post-install в этом случае не вызывается), поэтому post-upgrade = копия post-install.
#    rpcd reload, а не restart: restart выбрасывает пользователя из LuCI.
cat > "$W/scripts/post-install" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd reload 2>/dev/null
	ok=0
	for sid in $(ubus call session list 2>/dev/null | grep -oE '"[^"]+"' | tr -d '"'); do
		ubus call session destroy '{"ubus_rpc_session":"'"$sid"'"}' >/dev/null 2>&1 && ok=1
	done
	[ "$ok" = "1" ] || /etc/init.d/rpcd restart 2>/dev/null
}
exit 0
EOF
{ printf '#!/bin/sh\n'; sed 1d "$W/scripts/post-install"; } > "$W/scripts/post-upgrade"

{
	printf '#!/bin/sh\n'
	if [ -n "${PRE_DEINSTALL_FILE:-}" ]; then
		[ -f "$PRE_DEINSTALL_FILE" ] || { echo "Нет PRE_DEINSTALL_FILE: $PRE_DEINSTALL_FILE" >&2; exit 1; }
		# Убираем shebang и хвостовой exit 0, чтобы наш exit 0 не дублировался.
		sed '1{/^#!/d;}' "$PRE_DEINSTALL_FILE" | sed '${/^exit 0$/d;}'
	else
		[ -n "$PRE_DEINSTALL_CMD" ] && printf '%s >/dev/null 2>&1\n' "$PRE_DEINSTALL_CMD"
	fi
	printf 'exit 0\n'
} > "$W/scripts/pre-deinstall"

{
	printf '#!/bin/sh\n'
	if [ -n "${POST_DEINSTALL_FILE:-}" ]; then
		[ -f "$POST_DEINSTALL_FILE" ] || { echo "Нет POST_DEINSTALL_FILE: $POST_DEINSTALL_FILE" >&2; exit 1; }
		# Хвостовой exit 0 срезаем: иначе наш rm luci cache ниже недостижим.
		sed '1{/^#!/d;}' "$POST_DEINSTALL_FILE" | sed '${/^exit 0$/d;}'
	else
		[ -n "$POST_DEINSTALL_CMD" ] && printf '%s\n' "$POST_DEINSTALL_CMD"
	fi
	printf 'rm -f /tmp/luci-indexcache* 2>/dev/null\nrm -rf /tmp/luci-modulecache/ 2>/dev/null\nexit 0\n'
} > "$W/scripts/post-deinstall"
chmod 755 "$W"/scripts/*

# 4. Сборка. unshare -r нужен, чтобы файлы в пакете были root:root
#    (владелец берётся из файловой системы сборки; fakeroot со статическим apk не работает).
#    Зависимости ТОЛЬКО одной строкой: повторные --info depends: перезаписывают друг друга.
OUTFILE="$OUTDIR/${PKG}-${VERSION}.apk"
rm -f "$OUTFILE"
unshare -r "$APK" mkpkg \
	--info "name:${PKG}" \
	--info "version:${VERSION}" \
	--info "arch:${ARCH}" \
	--info "description:${DESCRIPTION}" \
	--info "license:${LICENSE}" \
	--info "depends:${DEPENDS}" \
	--script "post-install:$W/scripts/post-install" \
	--script "post-upgrade:$W/scripts/post-upgrade" \
	--script "pre-deinstall:$W/scripts/pre-deinstall" \
	--script "post-deinstall:$W/scripts/post-deinstall" \
	--output "$OUTFILE" \
	--files "$W/data"

echo "Собрано: $OUTFILE"
ls -la "$OUTFILE"
echo "Содержимое (apk adbdump | grep -E 'name:|mode:' для проверки владельцев и прав):"
"$APK" adbdump "$OUTFILE" | grep -E '^  - name:|^      - name:|depends:|    - ' | head -40
