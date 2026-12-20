#!/bin/sh
# ttcore — автоматический подбор блока circular для Zapret2 (YouTube / googlevideo)
# Прогоняет список стратегий-кандидатов на нескольких узлах googlevideo через
# blockcheck2 (как TSPU test), считает попытки по каждой версии TLS, отдельно —
# с отпечатком браузера (utlscurl, uTLS Chrome), отбрасывает «мягкие» узлы и
# нерабочие строки и собирает готовый блок circular. Конфиг Zapret2 НЕ меняет.
#
#   ttcore.sh start [-r ПОВТОРЫ] [-m both|curl|browser] [-n СТУПЕНЕЙ] [узел ...]
#   ttcore.sh status | stop | report | block
#
# Узлы: аргументами или файлом /usr/share/tspu-test/ttcore/nodes.txt (по одному в строке).
# Кандидаты: /usr/share/tspu-test/ttcore/candidates.txt (одна стратегия на строку, # — комментарий).
# Итог: /usr/share/tspu-test/ttcore/last_report.txt и last_block.txt (переживают перезагрузку).

VER=1.2.0
# Пакетная версия (TSPU test): база — в /usr/share/tspu-test/ttcore (переживает перезагрузку),
# бинари — в /usr/bin. Переопределяется переменными TTCORE_BASE/TTCORE_UTLS/TTCORE_SNIFF.
BASE=${TTCORE_BASE:-/usr/share/tspu-test/ttcore}
RUN=${TTCORE_RUN:-/tmp/ttcore}
PIDF=$RUN/pid
STATUS=$RUN/status
FLAG=$RUN/zapret2.was
UTLS=${TTCORE_UTLS:-/usr/bin/utlscurl}
SNIFF=${TTCORE_SNIFF:-/usr/bin/ytsniff}
ZDIR=${TTCORE_ZDIR:-/opt/zapret2}
BC=$ZDIR/blockcheck2.sh
ZINIT=${TTCORE_INIT:-/etc/init.d/zapret2}

mkdir -p "$RUN" "$BASE"

# Статус — по одному полю на строку. Так его безопасно читать sed'ом
# (никакого source: в msg= бывают пробелы, скобки и ;).
status_set() {
	_ss=$1
	shift
	# Пишем во временный файл и переименовываем: UI опрашивает status
	# каждые 5 с и не должен увидеть полупустой файл в момент записи.
	_tmp=$STATUS.$$
	{
		echo "state=$_ss"
		for _kv in "$@"; do echo "$_kv"; done
	} > "$_tmp" && mv -f "$_tmp" "$STATUS"
}

st_get() {
	sed -n "s/^$1=//p" "$STATUS" 2>/dev/null | head -n 1
}

# PID жив, даже если cmdline проверить не удалось (сразу после старта).
started() {
	[ -f "$PIDF" ] || return 1
	_SP=$(cat "$PIDF" 2>/dev/null)
	case "$_SP" in ''|*[!0-9]*) return 1 ;; esac
	kill -0 "$_SP" 2>/dev/null
}

beat() {
	date +%s > "$RUN/heartbeat" 2>/dev/null
}

alive() {
	[ -f "$PIDF" ] || return 1
	YP=$(cat "$PIDF" 2>/dev/null)
	case "$YP" in ''|*[!0-9]*) return 1 ;; esac
	kill -0 "$YP" 2>/dev/null || return 1
	# PID-файл переживает перезагрузку/аварию: без проверки cmdline
	# переиспользованный PID чужого процесса принимался за ttcore
	# (и do_stop мог убить посторонний процесс).
	grep -qa 'ttcore' "/proc/$YP/cmdline" 2>/dev/null || return 1
	return 0
}

usage() {
	cat <<EOF
ttcore $VER — подбор блока circular для YouTube (Zapret2)
  ttcore.sh start [-r 5] [-m both|curl|browser] [-n 6] [узел ...]
  ttcore.sh status   — ход работы
  ttcore.sh stop     — остановить (Zapret2 будет запущен обратно)
  ttcore.sh report   — последний отчёт
  ttcore.sh block    — только готовый блок
  ttcore.sh recover  — вернуть Zapret2 после аварийного обрыва подбора (kill -9/OOM)
  ttcore.sh selftest — проверка установки
  ttcore.sh nodes [сек]        — сам найти узлы googlevideo: слушает, куда ходит YouTube
                                 (смотрите YouTube на ПК/айфоне), пишет nodes.txt
  ttcore.sh auto [сек] [ключи start] — nodes, затем сразу start по найденным узлам
Узлы — конкретные rrN---sn-....googlevideo.com или sn-....googlevideo.com (из IPvFoo / DevTools).
EOF
}

# ---------------------------------------------------------------- поиск узлов
# Адреса Google (собственные узлы googlevideo). Всё остальное с именем
# *.googlevideo.com — кэш провайдера (Google Global Cache): его не тестируем.
# Google-префиксы и fake-IP — из общего файла ggc/google.awk (единый источник
# с live_report.awk и живой таблицей монитора). Если файла нет, не фильтруем.
is_google_awk=$(cat "$BASE/../ggc/google.awk" 2>/dev/null)
[ -n "$is_google_awk" ] || is_google_awk='function google(ip) { return 1 } function fakeip(ip) { return 0 }'

do_nodes() {
	SEC=${1:-180}
	case "$SEC" in ''|*[!0-9]*) echo "Время — число секунд 30..900"; return 1 ;; esac
	[ "$SEC" -ge 30 ] && [ "$SEC" -le 900 ] || { echo "Время — число секунд 30..900"; return 1; }
	[ -x "$SNIFF" ] || { echo "Нет $SNIFF"; return 1; }
	pgrep nfqws2 >/dev/null 2>&1 || echo "ВНИМАНИЕ: Zapret2 не запущен — YouTube может не грузиться, узлов будет мало."
	echo "Слушаю $SEC с. Сейчас смотрите YouTube на ПК и айфоне: несколько разных видео, 4K, шортсы."
	echo "(ничего не меняется — только читаются имена серверов из начала соединений)"
	"$SNIFF" -i br-lan,tailscale0 -t "$SEC" -f googlevideo.com > "$RUN/sniff.tsv" 2> "$RUN/sniff.err"
	R=$?
	[ "$R" = 0 ] || { echo "Ошибка ytsniff: $(head -2 "$RUN/sniff.err")"; return 1; }
	if [ ! -s "$RUN/sniff.tsv" ]; then
		echo "Узлов googlevideo не замечено. Смотрели YouTube во время записи? Повторите: ttcore nodes"
		return 1
	fi
	echo
	echo "Соединений  Узел                                        Адрес              Чей"
	awk -F'\t' "$is_google_awk"'
		{ split($3, ips, ","); g = google(ips[1]) ? "Google" : (fakeip(ips[1]) ? "fake-IP DNS (тестируем)" : "кэш провайдера (не тестируем)")
		  if (fakeip(ips[1])) fp = 1
		  printf "%-11s %-43s %-18s %s\n", $1, $2, ips[1], g }
		END { if (fp) print "Примечание: часть адресов — fake-IP локального DNS (198.18.x.x): реальный IP подменён, отличить GGC-кэш от Google по адресу нельзя, поэтому такие узлы включаются в список." }' "$RUN/sniff.tsv"
	# один узел = одна часть sn-...: rr2---sn-x и rr4---sn-x — тот же сервер. Складываем
	# соединения по узлу, берём 6 разных узлов Google (запас: часть адресов может быть
	# закрыта, пречек отбросит мёртвые и оставит живые); имя — самое нагруженное из rrN.
	# redirector.googlevideo.com и прочие не-rr имена — не видеоузлы, пропускаем.
	awk -F'\t' "$is_google_awk"'
		{ split($3, ips, ","); if (!google(ips[1]) && !fakeip(ips[1])) next
		  h = $2; if (h !~ /^([a-z0-9]+---)?sn-/) next
		  sn = h; sub(/^[a-z0-9]+---/, "", sn)
		  tot[sn] += $1; if ($1 > best[sn]) { best[sn] = $1; name[sn] = h } }
		END { for (sn in tot) print tot[sn] "\t" name[sn] }' "$RUN/sniff.tsv" | sort -rn | head -6 | cut -f2 > "$RUN/nodes.new"
	if [ ! -s "$RUN/nodes.new" ]; then
		echo
		echo "Все замеченные узлы — кэш провайдера. Его тестировать не нужно; nodes.txt не изменён."
		return 1
	fi
	[ -f "$BASE/nodes.txt" ] && cp "$BASE/nodes.txt" "$BASE/nodes.prev.txt"
	{ echo "# найдено ttcore nodes $(date '+%d.%m.%Y %H:%M'), по числу соединений"; cat "$RUN/nodes.new"; } > "$BASE/nodes.txt"
	echo
	echo "В $BASE/nodes.txt записаны самые нагруженные узлы Google (разные sn-…) ($(wc -l < "$RUN/nodes.new") шт.; старый список — nodes.prev.txt):"
	sed 's/^/  /' "$RUN/nodes.new"
	return 0
}

# ---------------------------------------------------------------- проверки
busy_other() {
	pgrep -f '[y]tsniff' >/dev/null 2>&1 && { echo "уже работает ytsniff (слушание сети)"; return 0; }
	pgrep -f '[t]spu-test _run' >/dev/null 2>&1 && { echo "идёт тест TSPU test"; return 0; }
	pgrep -f '[t]spu-test _validate' >/dev/null 2>&1 && { echo "идёт валидатор TSPU test"; return 0; }
	# Транспорт/прод/канарейка тоже работают с Zapret2 и его остановка
	# исказит их замеры (и наоборот).
	pgrep -f '[t]spu-test transport _run' >/dev/null 2>&1 && { echo "идёт транспортная проверка TSPU test"; return 0; }
	pgrep -f '[t]spu-test _prod' >/dev/null 2>&1 && { echo "идёт прод-проба TSPU test"; return 0; }
	pgrep -f '[t]spu-test _canary' >/dev/null 2>&1 && { echo "идёт канарейка TSPU test"; return 0; }
	pgrep -f '[b]lockcheck2.sh' >/dev/null 2>&1 && { echo "уже работает blockcheck2"; return 0; }
	pgrep -f '[b]lockcheckw' >/dev/null 2>&1 && { echo "работает blockcheckw (bcw)"; return 0; }
	return 1
}

norm_candidates() {
	# $1 — исходный файл, $2 — результат. Одна стратегия на строку, CRLF и комментарии убраны.
	tr -d '\r' < "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -vE '^(#|$)' | tr -s ' ' | awk '!seen[$0]++' > "$2"
}

do_start() {
	REP=5; MODE=both; NR=6
	while [ $# -gt 0 ]; do
		case "$1" in
			-r) [ $# -ge 2 ] || { echo "Ключ -r требует число"; exit 1; }; REP=$2; shift 2 ;;
			-m) [ $# -ge 2 ] || { echo "Ключ -m требует режим"; exit 1; }; MODE=$2; shift 2 ;;
			-n) [ $# -ge 2 ] || { echo "Ключ -n требует число"; exit 1; }; NR=$2; shift 2 ;;
			-*) echo "Неизвестный ключ: $1"; usage; exit 1 ;;
			*) break ;;
		esac
	done
	case "$REP" in ''|*[!0-9]*) echo "Повторы — число 1..10"; exit 1 ;; esac
	[ "$REP" -ge 1 ] && [ "$REP" -le 10 ] || { echo "Повторы — число 1..10"; exit 1; }
	case "$NR" in ''|*[!0-9]*) echo "Ступеней — число 2..10"; exit 1 ;; esac
	[ "$NR" -ge 2 ] && [ "$NR" -le 10 ] || { echo "Ступеней — число 2..10"; exit 1; }
	case "$MODE" in both|curl|browser) ;; *) echo "Режим: both, curl или browser"; exit 1 ;; esac

	NODE_SRC=file
	NODES="$*"
	[ -n "$NODES" ] && NODE_SRC=args
	[ -z "$NODES" ] && [ -s "$BASE/nodes.txt" ] && NODES=$(tr -d '\r' < "$BASE/nodes.txt" | grep -vE '^[[:space:]]*(#|$)' | tr '\n' ' ')
	[ -n "$NODES" ] || { echo "Нет узлов: укажите аргументами или в $BASE/nodes.txt"; exit 1; }
	for N in $NODES; do
		echo "$N" | grep -qE '^[A-Za-z0-9.-]+$' || { echo "Недопустимое имя узла: $N"; exit 1; }
		case "$N" in -*) echo "Недопустимое имя узла: $N"; exit 1 ;; esac
	done

	[ -x "$BC" ] || { echo "Не найден или не исполняемый $BC (Zapret2 не установлен?)"; exit 1; }
	[ -s "$BASE/candidates.txt" ] || { echo "Нет файла кандидатов $BASE/candidates.txt"; exit 1; }
	if [ "$MODE" != curl ]; then
		[ -x "$UTLS" ] || { echo "Нет $UTLS (нужен для режима browser/both). Запустите с -m curl или положите файл."; exit 1; }
		"$UTLS" --version >/dev/null 2>&1 || { echo "$UTLS не запускается на этом роутере"; exit 1; }
	fi
	if alive; then echo "ttcore уже работает. Ход: ttcore.sh status"; exit 0; fi
	if W=$(busy_other); then echo "Сейчас нельзя: $W. Дождитесь окончания."; exit 1; fi

	norm_candidates "$BASE/candidates.txt" "$RUN/cand.txt"
	# < и > — легитимный синтаксис диапазонов nfqws2 (--out-range=s1<d1).
	# blockcheck2 сам делает fallback без eval, поэтому такие строки безопасны.
	# Оставляем запрет только на символы, которые eval может выполнить/сломать.
	if grep -qE '[`$;&|]' "$RUN/cand.txt" || grep -q '\\' "$RUN/cand.txt"; then
		echo "В кандидатах недопустимые символы (\` \$ ; & | \\)."; exit 1
	fi
	BAD=$(grep -vn '^--' "$RUN/cand.txt" | head -3)
	[ -z "$BAD" ] || { echo "Строки кандидатов должны начинаться с --payload=... / --lua-desync=...:"; echo "$BAD"; exit 1; }
	NC=$(wc -l < "$RUN/cand.txt")
	[ "$NC" -ge 1 ] || { echo "Кандидатов нет"; exit 1; }

	NN=$(echo $NODES | wc -w)
	PER=0
	[ "$MODE" != browser ] && PER=$((PER + NC * 2))
	[ "$MODE" != curl ] && PER=$((PER + NC))
	EST=$(( (PER * NN * REP * 15 / 10 + NN * 60) / 60 + 1 ))
	rm -f "$RUN"/log.* "$RUN/deleg.log" "$RUN/report.txt" "$RUN/block.txt" "$RUN/ipdrop.warn"
	ZWAS=0; pgrep nfqws2 >/dev/null 2>&1 && ZWAS=1
	status_set starting
	: > "$RUN/heartbeat"
	# UI-режим (узлы из nodes.txt) разрешает дополнить список живыми именами
	# из GGC-live/ytsniff и исключить мёртвые адреса после пречека.
	if [ "$NODE_SRC" = file ]; then TTCORE_AUTONODES=1; else TTCORE_AUTONODES=0; fi
	export TTCORE_AUTONODES
	setsid /bin/sh "$0" _run "$REP" "$MODE" "$NR" "$EST" $NODES > "$RUN/run.log" 2>&1 < /dev/null &
	sleep 2
	# _run пишет PID сразу. Если его нет — запуск не состоялся: не выдаём
	# «Запущено» и не оставляем UI в вечном «подготовка/финализация».
	if ! started; then
		_s=$(st_get state); _m=$(st_get msg)
		case "$_s" in
			error) echo "Не запущено: ${_m:-ошибка подготовки}" ;;
			done) echo "Прогон завершился сразу после старта — смотрите отчёт: $0 report" ;;
			*) status_set error "msg=прогон не стартовал: процесс _run завершился сразу после запуска; подробности: $RUN/run.log"
			   echo "Не запущено: процесс прогона завершился сразу после старта. Лог: $RUN/run.log"; tail -n 5 "$RUN/run.log" 2>/dev/null ;;
		esac
		restore_zapret
		rm -f "$PIDF"
		exit 1
	fi
	echo "Запущено: узлов $NN, кандидатов $NC, повторов $REP, режим $MODE."
	echo "Оценка до предварительной проверки: примерно $EST мин; мёртвые адреса будут исключены, живыми останутся узлы из GGC-live/ytsniff."
	echo "Во время прогона Zapret2 выключен — YouTube и Discord не работают."
	echo "Можно закрыть терминал и выключить ПК; роутер НЕ перезагружать."
	[ "$ZWAS" = 1 ] || echo "Zapret2 сейчас уже выключен — после теста ttcore его НЕ включит (включите сами: /etc/init.d/zapret2 start)."
	echo "Ход: $0 status    Итог: $0 report"
}

# ---------------------------------------------------------------- фоновая часть
restore_zapret() {
	if [ -f "$FLAG" ]; then
		"$ZINIT" start >/dev/null 2>&1
		rm -f "$FLAG"
		echo "$(date '+%H:%M:%S') Zapret2 запущен обратно" >> "$RUN/run.log"
	fi
}

# Портативная замена pkill -f: на части сборок BusyBox pgrep есть, а pkill
# нет (в CLI tspu-test такой же helper). Скан /proc, свой PID пропускаем —
# bracket-трюк для pkill больше не нужен, собственный cmdline матчится
# только если паттерн передан аргументом.
kill_by_pattern() {
	for c in /proc/[0-9]*/cmdline; do
		P=${c%/cmdline}; P=${P##*/}
		[ "$P" = "$$" ] && continue
		grep -qa "$1" "$c" 2>/dev/null || continue
		kill "$P" 2>/dev/null
	done
}

bc_cleanup() {
	# blockcheck2 при аварии/таймауте может оставить свои nft-таблицы и nfqws2.
	# Чужие тесты не запускаются (do_start проверяет busy_other), поэтому
	# убираем только таблицы с префиксом blockcheck2-.
	kill_by_pattern 'blockcheck2.sh'
	sleep 1
	if [ "${BC_KILL_NFQ:-0}" = 1 ] || [ -f "$FLAG" ]; then
		pgrep nfqws2 >/dev/null 2>&1 && killall -9 nfqws2 2>/dev/null
	fi
	nft list tables 2>/dev/null | awk '$1=="table" && $2=="inet" && $3 ~ /^blockcheck2-/ {print $3}' | while read -r T; do
		nft delete table inet "$T" 2>/dev/null
	done
}

bc_pre_restore() {
	# Перед возвратом Zapret2 убираем тестовые nfqws2/таблицы blockcheck2.
	# После restore_zapret этот флаг уже нельзя ставить: иначе on_exit
	# убьёт только что запущенный рабочий nfqws2.
	BC_KILL_NFQ=1
	bc_cleanup
	BC_KILL_NFQ=0
}

on_exit() {
	RC=$?
	# Если blockcheck ещё работает — его надо добить и убрать его nfqws2.
	# Если do_run уже вернул Zapret2 (BPID пуст), убивать nfqws2 НЕЛЬЗЯ:
	# это только что восстановленный рабочий Zapret2.
	if [ -n "$BPID" ]; then
		kill "$BPID" 2>/dev/null
		BC_KILL_NFQ=1
	else
		BC_KILL_NFQ=0
	fi
	# На нормальном выходе bc_pre_restore уже всё убрал. Не вызываем
	# bc_cleanup повторно: его pkill может задеть blockcheck2, который
	# пользователь запустил сразу после завершения Подбора.
	if [ -n "$BPID" ] || [ -f "$FLAG" ]; then
		bc_cleanup
	fi
	# Таблицу inet zapret удаляем только если это МЫ остановили Zapret2
	# (FLAG). Иначе «ttcore.sh stop» на простое сносил бы рабочую таблицу
	# запущенного Zapret2.
	if [ -f "$FLAG" ]; then
		nft list table inet zapret >/dev/null 2>&1 && nft delete table inet zapret 2>/dev/null
	fi
	restore_zapret
	# Неожиданный выход (cd не удался, OOM, сигнал без обработчика) раньше
	# оставлял state=starting навсегда. Пишем явную ошибку, если do_run
	# не успел выставить терминальное состояние.
	if [ "${RUN_DONE:-0}" != 1 ]; then
		case "$(st_get state)" in
			done|error|stopped) ;;
			*) status_set error "msg=прогон прерван неожиданно (код $RC); Zapret2 возвращён, подробности: $RUN/run.log" ;;
		esac
	fi
	rm -f "$PIDF"
}

# Ранняя проверка узлов по TCP 443 ДО прогона blockcheck2.
# Нужна, чтобы сразу отличить IP-дроп (TCP не устанавливается) от SNI-фильтра
# и не гонять 10–40 минут кандидатов по адресам, которые закрыты целиком.
# Fake-IP (198.18/15) пропускаем: это не реальный сервер, проверить нельзя.
# Две попытки с паузой 1 с: одна попытка на мобильной/перегруженной сети
# давала ложный IP-дроп и останавливала весь прогон (замечание аудита 3.2.2).
#
# Проверка двухпутевая (аудит 3.1): сначала через уже включённый Zapret2,
# затем напрямую (на время blockcheck2 он всё равно выключается). Узел
# считается мёртвым только если TCP 443 не проходит ОБОИМИ путями. Иначе
# рабочая стратегия давала ложный «полный IP-дроп»: видео играло, а Подбор
# останавливался, не начав прогон.
precheck_probe() {
	# $1 — узел, $2 — IP. PC_OK=1, если TCP-сессия установилась.
	PC_TC=$(curl -4 -sk -o /dev/null --noproxy '*' \
		--connect-timeout 4 --max-time 6 \
		--resolve "$1:443:$2" \
		-w '%{time_connect}' "https://$1/" 2>/dev/null)
	case "$PC_TC" in ''|*[!0-9.]*) PC_TC=0 ;; esac
	PC_OK=0
	awk -v t="$PC_TC" 'BEGIN { exit !(t > 0) }' && PC_OK=1
}

# Все A-записи узла (до 4). busybox nslookup печатает либо
# "Address: 1.2.3.4", либо "Address 1: 1.2.3.4" — берём любой IPv4
# из строк Address после Name. Раньше использовался только первый адрес,
# и заблокированная первая A-запись объявляла живой узел мёртвым.
resolve_ips() {
	nslookup "$1" 2>/dev/null | awk '
		/^Name:/ { f = 1; next }
		f && /^Address/ {
			for (i = 2; i <= NF; i++)
				if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) print $i
		}' | awk '!seen[$0]++' | head -n 4
}

# Живые имена узлов, которые уже видели GGC-live-монитор или ytsniff.
# Нужны, когда nodes.txt устарел: монитор пишет точный SNI в sniff.tsv,
# даже если сами адреса из nodes.txt сейчас закрыты.
ggc_live_hosts() {
	{
		[ -s /tmp/tspu_monitor.sniff ] && awk -F'\t' \
			'$2 ~ /^([A-Za-z0-9]+---)?sn-[A-Za-z0-9.-]+\.googlevideo\.com$/ { print $2 }' \
			/tmp/tspu_monitor.sniff
		[ -s "$RUN/sniff.tsv" ] && awk -F'\t' \
			'$2 ~ /^([A-Za-z0-9]+---)?sn-[A-Za-z0-9.-]+\.googlevideo\.com$/ { print $2 }' \
			"$RUN/sniff.tsv"
		# Отчёт GGC-live переживает завершение монитора и содержит host-колонку
		# даже если sniff.tsv уже перезаписан или удалён. Имена бывают как
		# rr3---sn-..., так и sn-... (без префикса) — берём обе формы.
		[ -s /tmp/tspu_monitor.report ] && \
			grep -oE '([A-Za-z0-9]+---)?sn-[A-Za-z0-9.-]+\.googlevideo\.com' /tmp/tspu_monitor.report
	} 2>/dev/null | awk '!seen[$0]++'
}

precheck_nodes() {
	# $1: via — через активный Zapret2 (до его остановки), direct — напрямую.
	PC_STAGE=${1:-direct}
	PRECHECK_TSV="$RUN/precheck.tsv"
	[ "$PC_STAGE" = via ] && : > "$PRECHECK_TSV"
	[ -f "$PRECHECK_TSV" ] || : > "$PRECHECK_TSV"
	PC_NEW="$PRECHECK_TSV.new"
	: > "$PC_NEW"
	for PC_N in $NODES; do
		# Несколько A-записей: CDN отдаёт пул адресов, и первая может быть
		# закрыта при живых остальных. Первый адрес проверяем дважды
		# (защита от одиночного сбоя сети), остальные — по одному разу.
		PC_IPS=$(resolve_ips "$PC_N" | grep -vE '^198\.1[89]\.' | head -n 3)
		if [ -z "$PC_IPS" ]; then
			# DNS мог не ответить во втором проходе, хотя через Zapret2 узел
			# уже был живым. Не теряем такую строку: иначе via-only узел
			# выпадал из PC_LIVE/blockcheck и мог дать ложный «нет узлов».
			PC_ROW=$(awk -F'\t' -v n="$PC_N" '$1 == n && $3 == 1 { print; exit }' "$PRECHECK_TSV" 2>/dev/null)
			[ -n "$PC_ROW" ] && printf '%s\n' "$PC_ROW" >> "$PC_NEW"
			continue
		fi
		PC_FIRST=1
		PC_OK=0
		PC_USED=""
		PC_WTRIES=0
		for PC_A in $PC_IPS; do
			PC_MAXTRY=1
			[ "$PC_FIRST" = 1 ] && PC_MAXTRY=2
			PC_TRY=0
			while [ "$PC_TRY" -lt "$PC_MAXTRY" ]; do
				PC_TRY=$((PC_TRY + 1))
				precheck_probe "$PC_N" "$PC_A"
				if [ "$PC_OK" = 1 ]; then
					PC_USED=$PC_A
					PC_WTRIES=$PC_TRY
					break
				fi
				[ "$PC_TRY" -lt "$PC_MAXTRY" ] && sleep 1
			done
			PC_FIRST=0
			[ "$PC_OK" = 1 ] && break
		done
		PC_IP=${PC_USED:-$(echo $PC_IPS | awk '{print $1}')}
		PC_VIA=0
		if [ "$PC_STAGE" = direct ]; then
			PC_VIA=$(awk -F'\t' -v n="$PC_N" '$1 == n { print $3; exit }' "$PRECHECK_TSV" 2>/dev/null)
			case "$PC_VIA" in 1) PC_VIA=1 ;; *) PC_VIA=0 ;; esac
		fi
		[ "$PC_STAGE" = via ] && PC_VIA=$PC_OK
		if [ "$PC_STAGE" = direct ]; then
			PC_DIRECT=$PC_OK
		else
			PC_DIRECT=0
		fi
		# PC_WTRIES — попытки на адресе, который сработал. Попытки на
		# заведомо мёртвых адресах не делают живой узел «нестабильным».
		printf '%s\t%s\t%s\t%s\t%s\n' "$PC_N" "$PC_IP" "$PC_VIA" "$PC_DIRECT" "$PC_WTRIES" >> "$PC_NEW"
	done
	mv -f "$PC_NEW" "$PRECHECK_TSV"
	[ "$PC_STAGE" = via ] && return 0

	PC_CHECKED=0; PC_LIVE=0; PC_DEAD=0; PC_FLAKY=0; PC_VIAONLY=0; PC_DEAD_LIST=""
	TAB=$(printf '\t')
	while IFS="$TAB" read -r PC_N PC_IP PC_VIA PC_DIRECT PC_TRIES; do
		[ -n "$PC_N" ] || continue
		PC_CHECKED=$((PC_CHECKED + 1))
		if [ "$PC_VIA" = 1 ] || [ "$PC_DIRECT" = 1 ]; then
			PC_LIVE=$((PC_LIVE + 1))
			[ "$PC_VIA" = 1 ] && [ "$PC_DIRECT" = 0 ] && PC_VIAONLY=$((PC_VIAONLY + 1))
			case "$PC_TRIES" in
				''|*[!0-9]*) ;;
				*) [ "$PC_DIRECT" = 1 ] && [ "$PC_TRIES" -gt 1 ] && PC_FLAKY=$((PC_FLAKY + 1)) ;;
			esac
		else
			PC_DEAD=$((PC_DEAD + 1))
			PC_DEAD_LIST="$PC_DEAD_LIST $PC_N($PC_IP)"
		fi
	done < "$PRECHECK_TSV"
	return 0
}

# Диагностический отчёт для случая «нет ни одного живого тестового узла»:
# прогон кандидатов не имеет смысла, но пользователь должен увидеть причину
# в «Отчёте подбора», а не пустое поле. Блок не трогаем: старый рабочий
# блок остаётся доступен. Формулировки точные: недоступность конкретных
# адресов не равна блокировке YouTube и не доказывает неработоспособность
# стратегий — blockcheck по ним не запускался.
write_ipdrop_report() {
	{
		echo "=== ttcore: подбор блока circular для YouTube ==="
		echo "Режим: $MODE   повторов: $REP   кандидатов: $(wc -l < "$RUN/cand.txt" 2>/dev/null)   длительность: 0 мин"
		echo ""
		if [ "$PC_CHECKED" -eq 0 ]; then
			echo "СТОП ДО ПРОГОНА: нет проверяемых узлов — имена из nodes.txt не разрешились"
			echo "в реальный IPv4 (fake-IP 198.18/15 не проверяется: это не адрес сервера)."
		else
			echo "СТОП ДО ПРОГОНА: ни один тестовый узел не прошёл TCP 443"
			echo "Проверено узлов: $PC_CHECKED, у каждого — все найденные A-записи (до 3),"
			echo "две попытки на основном адресе; путь через Zapret2 и напрямую."
			echo "Мёртвые узлы:$PC_DEAD_LIST"
		fi
		echo ""
		echo "Это недоступность ИМЕННО ЭТИХ адресов CDN, а не блокировка YouTube целиком:"
		echo "видео может идти через другие узлы, которых нет в текущем nodes.txt."
		echo "Стратегии nfqws2 на этих адресах НЕ проверялись, поэтому вывод об их"
		echo "неработоспособности не делается."
		echo ""
		echo "Что делать:"
		echo "1. Включите Zapret2, откройте GGC-live-монитор на 1–2 мин при играющем видео"
		echo "   и повторите Подбор: живые узлы из монитора добавляются автоматически."
		echo "2. Либо нажмите «Найти узлы» при играющем видео и запустите Подбор снова."
		echo "3. Если живых узлов не нашлось и там — «Транспорт» покажет, ipdrop это или SNI:"
		echo "   ipdrop относится к конкретным IP; для видео с них нужен WARP/туннель,"
		echo "   на других узлах и SNI-фронтах nfqws2 может работать."
		echo "4. Подробности: $RUN/run.log"
	} > "$RUN/report.txt"
	cp "$RUN/report.txt" "$BASE/last_report.txt" 2>/dev/null
}

do_run() {
	REP=$1; MODE=$2; NR=$3; EST=$4; shift 4
	NODES="$*"
	RUN_DONE=0
	echo $$ > "$PIDF"
	BPID=""
	trap 'on_exit' EXIT
	trap 'RUN_DONE=1; status_set stopped; exit 0' INT TERM
	T0=$(date +%s)
	beat
	# Если узлы взяты из nodes.txt (режим UI), добавляем живые имена,
	# которые уже видел GGC-live-монитор/ytsniff. Это спасает от устаревшего
	# списка: видео играет через другие CDN-узлы, а старые четыре адреса
	# могут быть закрыты. Явно переданные пользователем узлы не расширяем.
	EXTRA_N=0
	if [ "${TTCORE_AUTONODES:-0}" = 1 ]; then
		for H in $(ggc_live_hosts); do
			case " $NODES " in *" $H "*) continue ;; esac
			NODES="${NODES:+$NODES }$H"
			EXTRA_N=$((EXTRA_N + 1))
			[ "$EXTRA_N" -ge 4 ] && break
		done
	fi
	echo "$(date '+%d.%m.%Y %H:%M:%S') старт: режим $MODE, повторов $REP, узлы: $NODES" > "$RUN/run.log"
	[ "$EXTRA_N" -gt 0 ] && echo "$(date '+%H:%M:%S') из GGC-live/ytsniff добавлено узлов: $EXTRA_N" >> "$RUN/run.log"
	status_set precheck
	beat

	# Сначала проверяем узлы через уже включённый Zapret2. Если стратегия
	# работает, узел нельзя объявлять IP-дропом только по «сырому» TCP.
	PRECHECK_VIA=0
	if pgrep nfqws2 >/dev/null 2>&1; then
		PRECHECK_VIA=1
		precheck_nodes via
		beat
	fi

	if pgrep nfqws2 >/dev/null 2>&1; then
		touch "$FLAG"
		"$ZINIT" stop >/dev/null 2>&1
		# init.d stop возвращается раньше фактической смерти nfqws2:
		# blockcheck2 на старте ругался «dpi bypass processes already running».
		N=0
		while pgrep nfqws2 >/dev/null 2>&1; do
			N=$((N + 1))
			[ "$N" -ge 8 ] && break
			sleep 1
		done
		pgrep nfqws2 >/dev/null 2>&1 && killall -9 nfqws2 2>/dev/null
	fi

	# Второй путь: напрямую. Итоговый «мёртвый» — только если не прошёл
	# ни через Zapret2, ни напрямую.
	precheck_nodes direct
	beat
	rm -f "$RUN/ipdrop.warn"
	if [ "$PC_CHECKED" -eq 0 ]; then
		write_ipdrop_report
		status_set error "msg=нет проверяемых узлов: имена из nodes.txt не разрешились в IPv4 (fake-IP 198.18/15 не проверяется); запустите «Найти узлы» или GGC-live при играющем видео"
		echo "$(date '+%H:%M:%S') СТОП: ни один узел не разрешился в реальный IPv4 — кандидаты не запускались" >> "$RUN/run.log"
		RUN_DONE=1
		exit 1
	fi
	if [ "$PC_DEAD" -eq "$PC_CHECKED" ]; then
		write_ipdrop_report
		status_set error "msg=нет живых тестовых узлов: $PC_CHECKED адресов не проходят TCP 443 ни напрямую, ни через Zapret2; это не доказывает блокировку YouTube — запустите GGC-live/«Найти узлы» при играющем видео"
		echo "$(date '+%H:%M:%S') СТОП: все $PC_CHECKED узлов не проходят TCP 443 обоими путями — кандидаты не запускались" >> "$RUN/run.log"
		echo "$(date '+%H:%M:%S') Проверены все A-записи (до 3) и живые имена из GGC-live/ytsniff; недоступность этих адресов не равна блокировке YouTube" >> "$RUN/run.log"
		RUN_DONE=1
		exit 1
	fi
	# Часть узлов мертва, часть жива: в blockcheck оставляем только живые.
	# Иначе каждый мёртвый адрес добавляет кандидатов×повторы×таймауты и
	# раздувает прогон, ничего не проверяя. Причина и список — в ipdrop.warn.
	if [ "${TTCORE_AUTONODES:-0}" = 1 ] && [ "$PC_DEAD" -gt 0 ]; then
		LIVE_NODES=""
		while IFS="$TAB" read -r N I V D W; do
			[ -n "$N" ] || continue
			{ [ "$V" = 1 ] || [ "$D" = 1 ]; } && LIVE_NODES="$LIVE_NODES $N"
		done < "$PRECHECK_TSV"
		LIVE_NODES=${LIVE_NODES# }
		if [ -n "$LIVE_NODES" ] && [ "$LIVE_NODES" != "$NODES" ]; then
			echo "$(date '+%H:%M:%S') мёртвые узлы исключены из прогона, в работе: $LIVE_NODES" >> "$RUN/run.log"
			NODES=$LIVE_NODES
		fi
	fi
	if [ "$PC_DEAD" -gt 0 ] || [ "$PC_FLAKY" -gt 0 ] || [ "$PC_VIAONLY" -gt 0 ]; then
		{
			if [ "$PC_VIAONLY" -gt 0 ]; then
				echo "ВАЖНО: $PC_VIAONLY из $PC_CHECKED узлов проходят только через активную стратегию Zapret2 — это SNI-фильтр, НЕ IP-дроп. Подбор продолжается."
			fi
			if [ "$PC_DEAD" -gt 0 ]; then
				echo "ВНИМАНИЕ: $PC_DEAD из $PC_CHECKED узлов не прошли TCP 443 ни напрямую, ни через Zapret2 (проверены все A-записи)."
				echo "В прогон они не включены; это недоступность конкретных адресов, а не блокировка YouTube. Живых узлов: $PC_LIVE."
			fi
			if [ "$PC_FLAKY" -gt 0 ]; then
				echo "ВНИМАНИЕ: $PC_FLAKY из $PC_CHECKED узлов ответили напрямую только со 2-й попытки — сеть нестабильна; одиночный отказ не считается IP-дропом."
			fi
		} > "$RUN/ipdrop.warn"
	fi

	# blockcheck2 не имеет собственного общего таймаута: зависший curl/nfqws2
	# оставлял Zapret2 выключенным навсегда. Сторожевой таймер следит за
	# ростом лога: нет новых байт BC_STALL секунд — прогон прерывается,
	# Zapret2 возвращается, статус становится error.
	BC_STALL=${TTCORE_STALL:-300}
	case "$BC_STALL" in ''|*[!0-9]*) BC_STALL=300 ;; esac
	[ "$BC_STALL" -ge 120 ] || BC_STALL=120

	MODES=""
	[ "$MODE" != curl ] && MODES="browser"
	[ "$MODE" != browser ] && MODES="$MODES curl"
	NC=$(wc -l < "$RUN/cand.txt")
	# curl может быть собран без TLS 1.3: тогда blockcheck проверит только
	# TLS 1.2, и TOTAL с NC*2 никогда не сойдётся. Для browser-режима
	# (utlscurl) остаётся один TLS 1.3.
	YTV=2
	if [ "$MODE" != browser ]; then
		if curl --help all >/tmp/ttcore_curl_help.$$ 2>/dev/null; then
			grep -q 'tlsv1\.3' /tmp/ttcore_curl_help.$$ || YTV=1
		fi
		rm -f /tmp/ttcore_curl_help.$$
	fi
	TOTAL=0
	for M in $MODES; do for N in $NODES; do
		if [ "$M" = browser ]; then TOTAL=$((TOTAL + NC)); else TOTAL=$((TOTAL + NC * YTV)); fi
	done; done

	cd "$ZDIR" || exit 1
	BC_TIMEOUT=0
	for M in $MODES; do
		for N in $NODES; do
			LOG="$RUN/log.$M.$N"
			echo "$(date '+%H:%M:%S') $M $N" >> "$RUN/run.log"
			if [ "$M" = browser ]; then
				BATCH=1 SCANLEVEL=force TEST=custom LIST_HTTPS_TLS12="$RUN/cand.txt" LIST_HTTPS_TLS13="$RUN/cand.txt" \
				DOMAINS="$N" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
				REPEATS=$REP CURL_HTTPS_GET=1 CURL_MAX_TIME=2.5 CURL="$UTLS" UTLSCURL_LOG="$RUN/deleg.log" \
				./blockcheck2.sh > "$LOG" 2>&1 &
			else
				BATCH=1 SCANLEVEL=force TEST=custom LIST_HTTPS_TLS12="$RUN/cand.txt" LIST_HTTPS_TLS13="$RUN/cand.txt" \
				DOMAINS="$N" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
				REPEATS=$REP CURL_HTTPS_GET=1 CURL_MAX_TIME=2.5 \
				./blockcheck2.sh > "$LOG" 2>&1 &
			fi
			BPID=$!
			BC_T0=$(date +%s)
			BC_CHANGE=$BC_T0
			BC_SIZE=-1
			while kill -0 "$BPID" 2>/dev/null; do
				DONE=$(cat "$RUN"/log.* 2>/dev/null | grep -c '^- curl_test_https')
				status_set running "cnt=$DONE" "total=$TOTAL" "mode=$M" "node=$N" "est_min=$EST" "started=$T0"
				beat
				BC_NOW=$(date +%s)
				BC_CSIZE=$(wc -c < "$LOG" 2>/dev/null || echo 0)
				[ "$BC_CSIZE" = "$BC_SIZE" ] || { BC_SIZE=$BC_CSIZE; BC_CHANGE=$BC_NOW; }
				if [ $((BC_NOW - BC_CHANGE)) -ge "$BC_STALL" ]; then
					echo "$(date '+%H:%M:%S') СТОП: blockcheck2 не пишет в лог ${BC_STALL}с ($M $N) — прерываю, возвращаю Zapret2" >> "$RUN/run.log"
					kill "$BPID" 2>/dev/null
					sleep 2
					kill -9 "$BPID" 2>/dev/null
					wait "$BPID" 2>/dev/null
					# Сторож уже сделал всю очистку сам (bc_pre_restore ниже).
					# Если оставить BPID, on_exit решит, что blockcheck2 ещё наш,
					# и убьёт nfqws2 сразу после restore_zapret.
					BPID=""
					BC_TIMEOUT=1
					break
				fi
				sleep 5
			done
			wait "$BPID" 2>/dev/null
			BPID=""
			[ "$BC_TIMEOUT" = 1 ] && break 2
		done
	done

	if [ "$BC_TIMEOUT" = 1 ]; then
		bc_pre_restore
		restore_zapret
		status_set error "msg=blockcheck timeout (${BC_STALL}s без вывода); Zapret2 возвращён"
		echo "$(date '+%H:%M:%S') прогон прерван сторожем; Zapret2 возвращён" >> "$RUN/run.log"
		RUN_DONE=1
		exit 1
	fi

	bc_pre_restore
	restore_zapret
	status_set analyzing
	beat
	analyze "$REP" "$MODE" "$NR" "$T0" $NODES
	cp "$RUN/report.txt" "$BASE/last_report.txt" 2>/dev/null
	cp "$RUN/block.txt" "$BASE/last_block.txt" 2>/dev/null
	status_set "done"
	beat
	RUN_DONE=1
	echo "$(date '+%H:%M:%S') готово" >> "$RUN/run.log"
}

# ---------------------------------------------------------------- разбор и сборка
analyze() {
	REP=$1; MODE=$2; NR=$3; T0=$4; shift 4
	NODES="$*"
	DUR=$(( ($(date +%s) - T0) / 60 ))
	# 1) сырые счётчики: mode node tls line ok tot ; базовая линия: mode node tls 0 open
	: > "$RUN/counts.tsv"
	for F in "$RUN"/log.*; do
		[ -f "$F" ] || continue
		B=${F##*/log.}; M=${B%%.*}; N=${B#*.}
		awk -v M="$M" -v N="$N" -v CF="$RUN/cand.txt" '
			BEGIN { while ((getline l < CF) > 0) { nc++; idx[l] = nc } }
			/^- curl_test_https_tls1[23] / {
				t = ($0 ~ /tls13/) ? 13 : 12
				s = $0; sub(/^.*: nfqws2 /, "", s)
				if (s in idx) { cur = idx[s]; f = 1; seen[t, cur] = 1 } else f = 0
				base = 0; next
			}
			/^\* curl_test_https_tls12/ { tl = 12 }
			/^\* curl_test_https_tls13/ { tl = 13 }
			/^- checking without DPI bypass/ { base = 1; f = 0; next }
			/^- / || /^clearing/ || /^\* / { if (base && $0 !~ /^- checking/) base = 0; f = 0 }
			base && /^!!!!! AVAILABLE !!!!!/ { openb[tl] = 1; base = 0 }
			base && /^UNAVAILABLE/ { base = 0 }
			f && /^\[attempt [0-9]+\]/ { tot[t, cur]++; if ($0 ~ /AVAILABLE/) ok[t, cur]++ }
			f && /^!!!!! AVAILABLE !!!!!/ && !((t, cur) in tot) { tot[t, cur]++; ok[t, cur]++ }
			f && /^UNAVAILABLE/ && !((t, cur) in tot) { tot[t, cur]++ }
			END {
				for (k in seen) { split(k, a, SUBSEP); print M "\t" N "\t" a[1] "\t" a[2] "\t" ok[k] + 0 "\t" tot[k] + 0 }
				for (t in openb) print M "\t" N "\t" t "\t0\t1\t1"
			}' "$F" >> "$RUN/counts.tsv"
	done

	# 2) анализ: мягкие/открытые узлы, баллы, лесенка
	PRIM=browser; [ "$MODE" = curl ] && PRIM=curl
	DELEG=0; [ -s "$RUN/deleg.log" ] && DELEG=$(wc -l < "$RUN/deleg.log")
	awk -F'\t' -v PRIM="$PRIM" -v NR_MAX="$NR" -v CF="$RUN/cand.txt" -v REP="$REP" \
	    -v NODES="$NODES" -v MODE="$MODE" -v DUR="$DUR" -v DELEG="$DELEG" -v BLK="$RUN/block.txt" \
	    -v VIAONLY="${PC_VIAONLY:-0}" '
	BEGIN {
		while ((getline l < CF) > 0) { nc++; cand[nc] = l }
		nn = split(NODES, node, " ")
		MIN_R = 0.20
	}
	{ m = $1; n = $2; t = $3; i = $4; o = $5; tt = $6
	  if (i == 0) { open[m, n, t] = 1; next }
	  OK[m, n, t, i] = o; TOT[m, n, t, i] = tt; has[m] = 1 }
	END {
		print "=== ttcore: подбор блока circular для YouTube ==="
		print "Режим: " MODE "   повторов: " REP "   кандидатов: " nc "   длительность: " DUR " мин"
		print "Главная метрика: " (PRIM == "browser" ? "TLS 1.3 с отпечатком браузера (uTLS Chrome)" : "TLS 1.3 через curl")
		if (VIAONLY > 0) print "Пречек: " VIAONLY " узлов проходят только через активную стратегию Zapret2 — это SNI-фильтр, не IP-дроп."
		if (DELEG > 0) print "ВНИМАНИЕ: " DELEG " проверок браузерного режима ушли в обычный curl (неизвестные аргументы) - браузерные цифры неточны."
		print ""
		# классификация узлов по главной метрике (TLS 1.3)
		print "--- Узлы ---"
		nh = 0
		for (k = 1; k <= nn; k++) {
			n = node[k]; full = 0; any = 0
			for (i = 1; i <= nc; i++) if ((PRIM, n, 13, i) in TOT) { any++; if (TOT[PRIM, n, 13, i] > 0 && OK[PRIM, n, 13, i] == TOT[PRIM, n, 13, i]) full++ }
			cls = "трудный"
			# Сначала открытость: при SCANLEVEL=force открытый узел может не иметь
			# строк кандидатов, и раньше он ошибочно попадал в «нет данных».
			if (open[PRIM, n, 13] || open["curl", n, 13]) cls = "открыт БЕЗ обхода (не фильтруется) - исключён"
			else if (any == 0) cls = "нет данных (узел не резолвится или скан прерван)"
			else if (full >= 0.5 * any) cls = "мягкий (" full " из " any " строк 100 %) - исключён"
			if (cls == "трудный") { nh++; hard[nh] = n }
			if (cls ~ /мягкий/) nsoft++
			print n ": " cls
		}
		print ""
		if (nh == 0) {
			print "Трудных узлов нет - выбирать не из чего. Возьмите узлы, на которых видео реально тормозит."
			exit
		}
		# баллы: покрытие узлов и доля успешных попыток важнее сырой суммы P
		for (i = 1; i <= nc; i++) {
			P[i] = 0; C13[i] = 0; C12[i] = 0; PT[i] = 0; COV[i] = 0
			for (h = 1; h <= nh; h++) {
				n = hard[h]
				P[i] += OK[PRIM, n, 13, i]; PT[i] += TOT[PRIM, n, 13, i]
				if (OK[PRIM, n, 13, i] > 0) COV[i]++
				C13[i] += OK["curl", n, 13, i]; C12[i] += OK["curl", n, 12, i]
			}
			R[i] = PT[i] > 0 ? P[i] / PT[i] : 0
			# 1/20 и 2/20 — случайные попадания, а не рабочая стратегия.
			# В блок идут только кандидаты с долей успеха >= 20%.
			qual[i] = (P[i] > 0 && R[i] >= MIN_R) ? 1 : 0
			allok = 0
			for (k = 1; k <= nn; k++) for (mm in has) allok += OK[mm, node[k], 13, i] + OK[mm, node[k], 12, i]
			dead[i] = (allok == 0)
		}
		print "--- Кандидаты (успешных попыток на трудных узлах) ---"
		hdr = sprintf("%-3s %-9s %-7s", "N", (PRIM == "browser" ? "брауз1.3" : "curl1.3"), "покр")
		for (h = 1; h <= nh; h++) hdr = hdr sprintf(" %-6s", "у" h)
		if (has["curl"] && PRIM == "browser") hdr = hdr sprintf(" %-8s", "curl1.3")
		if (has["curl"]) hdr = hdr sprintf(" %-8s", "curl1.2")
		print hdr "  стратегия"
		print "Сортировка: сначала покрытие трудных узлов, затем доля успешных попыток, затем объём."
		print "Порог для блока: >= 20% успешных попыток; 1/20 и 2/20 — случайные попадания, не стратегия."
		# сортировка по покрытию, затем по доле успеха, затем по P/C13/C12
		for (i = 1; i <= nc; i++) ord[i] = i
		for (a = 1; a <= nc; a++) for (b = a + 1; b <= nc; b++) {
			x = ord[a]; y = ord[b]
			if (COV[y] > COV[x] || (COV[y] == COV[x] && (R[y] > R[x] || (R[y] == R[x] && (P[y] > P[x] || (P[y] == P[x] && (C13[y] > C13[x] || (C13[y] == C13[x] && C12[y] > C12[x])))))))) { ord[a] = y; ord[b] = x }
		}
		for (a = 1; a <= nc; a++) {
			i = ord[a]
			line = sprintf("%-3d %-9s %-7s", i, P[i] "/" PT[i], COV[i] "/" nh)
			for (h = 1; h <= nh; h++) line = line sprintf(" %-6s", OK[PRIM, hard[h], 13, i] + 0 "/" TOT[PRIM, hard[h], 13, i] + 0)
			if (has["curl"] && PRIM == "browser") line = line sprintf(" %-8s", C13[i])
			if (has["curl"]) line = line sprintf(" %-8s", C12[i])
			note = ""
			if (!qual[i]) note = "   [ниже порога 20% — в блок не включается]"
			else if (dead[i]) note = "   [0 везде" (nsoft ? ", даже на мягком узле: ТСПУ это отсекает или ваша версия Zapret2 это не поддерживает]" : "]")
			print line "  " cand[i] note
		}
		print ""
		for (h = 1; h <= nh; h++) print "у" h " = " hard[h]
		print ""
		# лесенка: жадное покрытие узлов
		maxP = 0; nqual = 0
		for (i = 1; i <= nc; i++) if (qual[i]) { nqual++; if (P[i] > maxP) maxP = P[i] }
		if (nqual == 0) {
			print "--- ДИАГНОСТИКА ---"
			print "Ни один кандидат не набрал порог 20% успешных попыток на трудных узлах."
			print "Строка с 1–2 успехами из 20 — случайность, а не рабочая стратегия; блок из неё НЕ собираем."
			print "Если успехов 0 у всех на нескольких узлах — это IP-дроп (адресное закрытие видеодоменов)."
			print "Пакетные стратегии nfqws2 такие IP не пробивают: нужен WARP (Cloudflare) на устройствах"
			print "или другой туннель. На SNI-фронтах и живых узлах nfqws2 продолжает работать."
			print "Проверьте вкладку «Транспорт»: вердикт ipdrop подтверждает это."
			exit
		}
		for (h = 1; h <= nh; h++) cov[h] = 0
		nr = 0
		while (nr < NR_MAX) {
			best = 0; bg = -1
			for (i = 1; i <= nc; i++) {
				if (used[i] || !qual[i]) continue
				if (cand[i] !~ /--payload=tls_client_hello/ && cand[i] ~ /--payload=/) continue
				g = 0
				for (h = 1; h <= nh; h++) { v = OK[PRIM, hard[h], 13, i] - cov[h]; if (v > 0) g += v }
				sc = g * 10000 + R[i] * 1000 + P[i] * 10 + C13[i] + C12[i] / 10
				if (nr > 0 && g == 0 && P[i] < 0.5 * maxP) continue
				if (sc > bg) { bg = sc; best = i }
			}
			if (!best) break
			nr++; rung[nr] = best; used[best] = 1
			for (h = 1; h <= nh; h++) if (OK[PRIM, hard[h], 13, best] > cov[h]) cov[h] = OK[PRIM, hard[h], 13, best]
		}
		print "--- Лесенка (порядок ступеней) ---"
		for (r = 1; r <= nr; r++) {
			i = rung[r]
			why = (r == 1) ? "лучшая в среднем" : "закрывает узлы, где слабее предыдущие"
			print r ". кандидат " i " (" P[i] "/" PT[i] ") - " why
		}
		print ""
		print "--- Готовый блок (вставить целиком вместо текущего) ---"
		out = "--out-range=-s34228\n--in-range=-s5556\n--lua-desync=circular:fails=2:time=60:retrans=3:nld=2:reset\n--in-range=x\n--payload=tls_client_hello"
		for (r = 1; r <= nr; r++) {
			nt = split(cand[rung[r]], tok, " ")
			for (k = 1; k <= nt; k++) if (tok[k] ~ /^--lua-desync=/) out = out "\n" tok[k] ":strategy=" r
		}
		print out
		print out > BLK
		print ""
		print "--- Что дальше ---"
		print "1. Сохраните текущий блок (он в Drive / в профиле Zapret2), вставьте новый, перезапустите Zapret2."
		print "2. Проверка ДОМА, не через Tailscale: 4K60 obSH5F2DYvk 5 мин (буфер, потери кадров) + айфон (авиарежим 5 с, минута)."
		print "3. Сравнение блоков при живом Zapret2 - TSPU test, вкладка «Прод-проба», 120 с на трудном узле (% успешных)."
		print "4. Узлы ведут себя по-разному: можно попробовать nld=3 вместо nld=2 в строке circular - у каждого узла будет своя ступень."
		print "Цифры curl/uTLS - отбор кандидатов; решают ПК и айфон."
	}' "$RUN/counts.tsv" > "$RUN/report.txt"
}

# ---------------------------------------------------------------- команды
do_status() {
	if [ ! -f "$STATUS" ]; then echo "ttcore ещё не запускался."; return; fi
	# Не source-им STATUS: в msg=blockcheck timeout (...) есть пробелы,
	# скобки и ; — shell пытался выполнять их как команды (SC1090/SC2154).
	sv() { st_get "$1"; }
	ST=$(sv state); CNT=$(sv cnt); TOTAL=$(sv total)
	MODE=$(sv mode); NODE=$(sv node); EST=$(sv est_min); STARTED=$(sv started)
	MSG=$(sv msg)
	case "$CNT" in ''|*[!0-9]*) CNT=0 ;; esac
	case "$TOTAL" in ''|*[!0-9]*) TOTAL=0 ;; esac
	case "$EST" in ''|*[!0-9]*) EST=0 ;; esac
	case "$STARTED" in ''|*[!0-9]*) STARTED=$(date +%s) ;; esac
	case "$ST" in
		running)
			P=0; [ "$TOTAL" -gt 0 ] && P=$((CNT * 100 / TOTAL))
			[ "$P" -le 100 ] || P=100
			ELSEC=$(( $(date +%s) - STARTED )); EL=$(( ELSEC / 60 ))
			# Остаток по РЕАЛЬНОЙ скорости, а не «оценка минус прошедшее»: стартовая
			# оценка занижена (blockcheck на живых узлах медленнее), и наивная разница
			# показывала «~1 мин» на середине прогона.
			if [ "$CNT" -gt 0 ] && [ "$TOTAL" -gt "$CNT" ]; then
				REM=$(( (ELSEC * (TOTAL - CNT) + CNT * 60 - 1) / (CNT * 60) ))
			else
				REM=$(( EST - EL ))
			fi
			[ "$REM" -ge 0 ] || REM=0
			echo "Идёт: $P % ($CNT из $TOTAL проверок), сейчас $MODE $NODE; прошло $EL мин, осталось ~$REM мин."
			alive || echo "ВНИМАНИЕ: процесс не найден - возможно, прерван. Проверьте Zapret2: /etc/init.d/zapret2 start" ;;
		analyzing) echo "Подсчёт результатов..." ;;
		precheck) echo "Предварительная проверка узлов: TCP 443 по всем A-записям, через Zapret2 и напрямую; мёртвые адреса исключаются, живые добавляются из GGC-live/ytsniff." ;;
		done) echo "Готово. Отчёт: $0 report   Блок: $0 block" ;;
		stopped) echo "Остановлено. Zapret2 возвращён (если работал)." ;;
		starting) echo "Запускается..." ;;
		error)
			echo "Ошибка: ${MSG:-неизвестная}."
			alive || echo "Прогон не идёт; Zapret2 должен быть возвращён. Проверьте: /etc/init.d/zapret2 status" ;;
		*) echo "Состояние: ${ST:-?}" ;;
	esac
	[ -s "$RUN/ipdrop.warn" ] && { echo ""; cat "$RUN/ipdrop.warn"; }
	tail -3 "$RUN/run.log" 2>/dev/null
	if ! alive && [ -f "$FLAG" ]; then
		echo ""
		echo "ВНИМАНИЕ: подбор был прерван, Zapret2 мог остаться выключен. Вернуть: $0 recover"
	fi
}

# Идея из ttcore 1.4.2: аварийное восстановление. Если подбор убили
# (kill -9, OOM, перезагрузка), trap не срабатывает и FLAG остаётся.
# Явная команда возвращает Zapret2, не трогая чужой blockcheck2.
do_recover() {
	if [ ! -f "$FLAG" ]; then
		echo "Аварийного флага нет: этот подбор Zapret2 не останавливал."
		pgrep nfqws2 >/dev/null 2>&1 && echo "Zapret2: работает" || echo "Zapret2: не запущен (запуск: /etc/init.d/zapret2 start)"
		return 0
	fi
	if alive; then
		echo "Подбор ещё идёт — дождитесь или остановите: $0 stop"
		return 1
	fi
	if pgrep -f '[b]lockcheck2.sh' >/dev/null 2>&1; then
		echo "Работает blockcheck2 — не трогаю Zapret2; дождитесь завершения."
		return 1
	fi
	"$ZINIT" start >/dev/null 2>&1
	rm -f "$FLAG"
	echo "$(date '+%d.%m.%Y %H:%M:%S') recover: Zapret2 запущен после аварийного обрыва" >> "$BASE/recover.log" 2>/dev/null
	if pgrep nfqws2 >/dev/null 2>&1; then
		echo "state=ok msg=Zapret2 запущен после аварийного обрыва подбора"
	else
		echo "state=error msg=Zapret2 не запустился: проверьте /etc/init.d/zapret2 start и logread"
	fi
}

do_selftest() {
	echo "ttcore $VER"
	[ -f "$BC" ] && echo "blockcheck2: есть ($BC)" || echo "blockcheck2: НЕТ ($BC)"
	[ -s "$BASE/candidates.txt" ] && echo "кандидатов: $(grep -vcE '^[[:space:]]*(#|$)' "$BASE/candidates.txt")" || echo "кандидатов: файл не найден"
	[ -s "$BASE/nodes.txt" ] && echo "узлов в nodes.txt: $(grep -vcE '^[[:space:]]*(#|$)' "$BASE/nodes.txt")"
	if [ -x "$UTLS" ]; then
		# iana.org по фиксированному адресу: проверка, что utlscurl работает и шлёт браузерный hello
		T=$("$UTLS" -w "%{time_total}" --connect-to iana.org::192.0.43.8 -Ss --max-time 8 --tlsv1.3 https://iana.org -o /dev/null 2>"$RUN/selftest.err")
		R=$?
		if [ "$R" = 0 ]; then echo "utlscurl: работает (iana.org за ${T} с, отпечаток браузера Chrome)"
		else echo "utlscurl: ошибка $R: $(head -1 "$RUN/selftest.err")"; fi
	else
		echo "utlscurl: нет файла $UTLS — доступен только режим -m curl"
	fi
	if [ -x "$SNIFF" ]; then
		"$SNIFF" -i br-lan,tailscale0 -t 1 -f googlevideo.com >/dev/null 2>"$RUN/selftest.err" \
			&& echo "ytsniff: работает ($(head -1 "$RUN/selftest.err" | sed 's/ytsniff: //'))" \
			|| echo "ytsniff: ошибка: $(head -1 "$RUN/selftest.err")"
	else
		echo "ytsniff: нет файла $SNIFF — команды nodes/auto недоступны"
	fi
	echo "свободно во флеше: $(df -h /overlay 2>/dev/null | awk 'NR==2{print $4}')"
	if W=$(busy_other); then echo "сейчас занято: $W"; else echo "занятых тестов нет — можно запускать"; fi
}

do_stop() {
	BC_KILL_NFQ=0
	WAS=0
	# FLAG остаётся, если ttcore сам останавливал Zapret2. В этом случае
	# тестовые nfqws2 — наши, их можно добить. Без FLAG nfqws2 может быть
	# рабочим Zapret2 пользователя.
	[ -f "$FLAG" ] && BC_KILL_NFQ=1
	if alive; then
		WAS=1
		BC_KILL_NFQ=1
		YP=$(cat "$PIDF" 2>/dev/null)
		kill "$YP" 2>/dev/null
		W=0
		while [ "$W" -lt 8 ]; do alive || break; sleep 1; W=$((W + 1)); done
		alive && kill -9 "$YP" 2>/dev/null
	fi
	# Если Подбор не запущен и FLAG нет, blockcheck2 может принадлежать
	# основному Тесту/Валидатору — его нельзя убивать.
	if [ "$WAS" = 1 ] || [ -f "$FLAG" ]; then
		bc_cleanup
	fi
	# Только если это МЫ останавливали Zapret2 (FLAG): иначе удаление
	# inet zapret сносило таблицу работающего Zapret2 на простое.
	if [ -f "$FLAG" ]; then
		nft list table inet zapret >/dev/null 2>&1 && nft delete table inet zapret 2>/dev/null
	fi
	restore_zapret
	rm -f "$PIDF"
	status_set stopped
	echo "Остановлено. Zapret2: $(pgrep nfqws2 >/dev/null && echo работает || echo 'НЕ запущен (если должен - /etc/init.d/zapret2 start)')"
}

case "$1" in
	start) shift; do_start "$@" ;;
	_run) shift; do_run "$@" ;;
	_analyze) shift; analyze "$@"; cat "$RUN/report.txt" ;;
	status) do_status ;;
	stop) do_stop ;;
	recover) do_recover ;;
	selftest) do_selftest ;;
	nodes) shift; do_nodes "$@" ;;
	auto) shift
		if W=$(busy_other); then echo "Сейчас нельзя: $W. Дождитесь окончания."; exit 1; fi
		if alive; then echo "ttcore уже работает. Ход: ./ttcore.sh status"; exit 1; fi
		# Старый status от прошлого прогона не должен выглядеть как текущий
		# во время слушания и при раннем сбое nodes.
		rm -f "$STATUS" "$PIDF" "$RUN/heartbeat"
		SEC=180
		case "$1" in ''|-*) ;; *) SEC=$1; shift ;; esac
		do_nodes "$SEC" || exit 1
		echo
		do_start "$@" ;;
	report) cat "$BASE/last_report.txt" 2>/dev/null || echo "Отчёта ещё нет." ;;
	block) cat "$BASE/last_block.txt" 2>/dev/null || echo "Блока ещё нет." ;;
	*) usage ;;
esac
