#!/bin/sh
# ============================================================
#  TSPU test — самодостаточный клиент для Linux и macOS
#  Заливает ядро теста (v2.2, 16 стратегий) на роутер по SSH,
#  запускает blockcheck2, показывает живой прогресс, копирует отчёт.
#  Работает на ЛЮБОМ роутере с Zapret2 (/opt/zapret2) — пакет
#  luci-app-tspu-test не нужен.
#  Требует: ssh + expect (macOS: встроен; Linux: apt/dnf/pacman install expect)
# ============================================================

APPVER="3.1.0"
BASEDIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
RES="$BASEDIR/tspu_test_results"
CONF="$BASEDIR/.tspu-client.ini"
REMOTE_SCRIPT="/tmp/zapret_class_test.sh"
REMOTE_B64="/tmp/zapret_class_test.b64"
REMOTE_OUT="/tmp/zapret_class_test.out"
UPLOAD_OK="ZT_UPLOAD_OK"

get_conf() { # $1=key $2=default
    if [ -f "$CONF" ]; then
        _v=$(grep "^$1=" "$CONF" 2>/dev/null | head -n 1 | cut -d= -f2-)
        [ -n "$_v" ] && { printf '%s\n' "$_v"; return; }
    fi
    printf '%s\n' "$2"
}
set_conf() { # $1=key $2=value
    if [ -f "$CONF" ]; then
        grep -v "^$1=" "$CONF" > "$CONF.tmp" 2>/dev/null || true
        mv "$CONF.tmp" "$CONF"
    fi
    printf '%s=%s\n' "$1" "$2" >> "$CONF"
}

# ---------- ядро теста (встроено в конец файла) ----------
extract_kernel() {
    sed -n '/^#__SH_PAYLOAD__#$/,/^#__SH_PAYLOAD_END__#$/p' "$0" | sed '1d;$d'
}

# ---------- expect-транспорт ----------
ssh_exec() { # $1=команда [$2=таймаут с]; вывод в stdout
    _cmd="$1"; _to="${2:-60}"
    TSPU_HOST="$RHOST" TSPU_USER="$RUSER" TSPU_PASS="$RPASS" TSPU_CMD="$_cmd" \
    expect -c '
        set timeout '"$_to"'
        log_user 0
        spawn ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                  -o ConnectTimeout=12 $env(TSPU_USER)@$env(TSPU_HOST) $env(TSPU_CMD)
        expect {
            -re "(?i)password:" { send "$env(TSPU_PASS)\r" }
            -re "(?i)yes/no"    { send "yes\r"; exp_continue }
            eof                  { exit 2 }
            timeout              { exit 3 }
        }
        log_user 1
        expect eof
        exit [lindex [wait] 3]
    '
}

test_remote_base64() {
    ssh_exec 'command -v base64 >/dev/null 2>&1 && echo ZT_B64_YES || echo ZT_B64_NO' 20 | grep -q ZT_B64_YES
}

size_marker() {
    printf 'echo %s; echo "__ZT_SIZE_$(wc -c < %s)__"' "$UPLOAD_OK" "$REMOTE_SCRIPT"
}

upload_b64() { # $1=файл ядра; вывод: маркер + __ZT_SIZE_n__
    TMPB=$(mktemp)
    base64 "$1" | fold -w 76 > "$TMPB" || { rm -f "$TMPB"; return 1; }
    ssh_exec ": > $REMOTE_B64" 20 >/dev/null
    _pkt=""; _len=0
    # пакетная дозапись: до ~6 КБ на exec-команду (лимит Dropbear ~9 КБ)
    while IFS= read -r _l; do
        _piece="echo '$_l' >> $REMOTE_B64;"
        _plen=${#_piece}
        if [ $((_len + _plen)) -gt 6000 ]; then
            ssh_exec "$_pkt" 30 >/dev/null
            _pkt="$_piece"; _len=$_plen
        else
            _pkt="$_pkt$_piece"; _len=$((_len + _plen))
        fi
    done < "$TMPB"
    [ -n "$_pkt" ] && ssh_exec "$_pkt" 30 >/dev/null
    rm -f "$TMPB"
    ssh_exec "base64 -d $REMOTE_B64 > $REMOTE_SCRIPT && rm -f $REMOTE_B64 && $(size_marker)" 30
}

upload_text() { # $1=файл ядра; heredoc-чанки ~6,3 КБ (на роутере нужен только cat)
    TMPN=$(mktemp)
    tr -d '\r' < "$1" > "$TMPN"
    [ -n "$(tail -c 1 "$TMPN" 2>/dev/null)" ] && printf '\n' >> "$TMPN"
    _acc=""; _acc_len=0; _first=1
    _flush() {
        [ -z "$_acc" ] && return 0
        if [ "$_first" = 1 ]; then
            _head="cat > $REMOTE_SCRIPT <<'ZTTEXT1'"
        else
            _head="cat >> $REMOTE_SCRIPT <<'ZTTEXT1'"
        fi
        ssh_exec "$_head
$_acc
ZTTEXT1" 30 >/dev/null
        _first=0; _acc=""; _acc_len=0
    }
    while IFS= read -r _l; do
        _len=${#_l}
        if [ $((_acc_len + _len + 1)) -gt 6300 ]; then _flush; fi
        if [ -z "$_acc" ]; then _acc="$_l"; else _acc="$_acc
$_l"; fi
        _acc_len=$((_acc_len + _len + 1))
    done < "$TMPN"
    _flush
    rm -f "$TMPN"
    ssh_exec "$(size_marker)" 30
}

confirm_size() { # $1=вывод загрузки $2=ожидаемый размер; echo size или пусто
    printf '%s\n' "$1" | grep -q "$UPLOAD_OK" || return 1
    _s=$(printf '%s\n' "$1" | sed -n 's/.*__ZT_SIZE_\([0-9]*\)__.*/\1/p' | head -n 1)
    [ -n "$_s" ] && [ "$_s" = "$2" ] && { printf '%s\n' "$_s"; return 0; }
    return 1
}

launch_test() { # $1=домены $2=повторы $3=ожидание; echo PID
    _nohup="nohup "
    _try=1
    while [ $_try -le 2 ]; do
        _out=$(ssh_exec ": > $REMOTE_OUT; ${_nohup}sh -c 'sh $REMOTE_SCRIPT /tmp/list_stage1.txt \"$1\" \"$2\" \"$3\"; echo __ZT_RC_\$?__' > $REMOTE_OUT 2>&1 & echo __ZT_PID_\$!__" 30)
        _pid=$(printf '%s\n' "$_out" | sed -n 's/.*__ZT_PID_\([0-9]*\)__.*/\1/p' | head -n 1)
        [ -n "$_pid" ] || return 1
        sleep 2
        if ssh_exec "kill -0 $_pid 2>/dev/null; echo __ZT_ALIVE_\$?__" 20 | grep -q '__ZT_ALIVE_0__'; then
            printf '%s\n' "$_pid"
            return 0
        fi
        printf 'Процесс умер сразу (вероятно, на прошивке нет nohup). Повторяю без него...\n'
        _nohup=""
        _try=$((_try + 1))
    done
    return 1
}

poll_run() { # живой прогресс до завершения; $1=макс. минут
    _deadline=$(( $(date +%s) + ${1:-40} * 60 ))
    while :; do
        _tail=$(ssh_exec "tail -c 400 $REMOTE_OUT 2>/dev/null | tr '\r' '\n' | tail -n 3" 20)
        printf '\r%s' "$(printf '%s' "$_tail" | tr -d '\n' | tail -c 110)"
        if printf '%s\n' "$_tail" | grep -q '__ZT_RC_'; then printf '\n'; return 0; fi
        if [ "$(date +%s)" -gt "$_deadline" ]; then
            printf '\nТаймаут прогона (%s мин). Тест на роутере продолжает работать,\n' "${1:-40}"
            printf 'логи: %s и %s\n' "$REMOTE_OUT" "/tmp/class_test.log"
            return 1
        fi
        sleep 3
    done
}

copy_report() {
    # от первого «=== ИТОГ» до ПОСЛЕДНЕГО «=== конец отчёта ===» (все домены)
    _awkprog=' /=== ИТОГ/ { if (!f) f=1 } f { buf[++n]=$0 } /=== конец отчёта ===/ { last=n } END { for (i=1; i<=last; i++) print buf[i] } '
    _rep=$(ssh_exec "awk '$_awkprog' $REMOTE_OUT 2>/dev/null" 30)
    if [ -z "$(printf '%s' "$_rep" | tr -d '[:space:]')" ]; then
        printf 'Отчёт не найден в выводе теста.\n'
        return 1
    fi
    mkdir -p "$RES"
    _f="$RES/tspu_report_$(date +%Y%m%d-%H%M%S).txt"
    printf '%s\n' "$_rep" > "$_f"
    printf 'Отчёт сохранён: %s\n' "$_f"
    if command -v pbcopy >/dev/null 2>&1; then pbcopy < "$_f" && printf 'И скопирован в буфер обмена.\n'
    elif command -v wl-copy >/dev/null 2>&1; then wl-copy < "$_f" && printf 'И скопирован в буфер обмена.\n'
    elif command -v xclip >/dev/null 2>&1; then xclip -selection clipboard < "$_f" && printf 'И скопирован в буфер обмена.\n'
    else printf 'Буфер обмена недоступен (нет pbcopy/wl-copy/xclip) — отчёт в файле.\n'; fi
}

save_log() { # $1=short|full
    if [ "$1" = "short" ]; then _cmd="cat /tmp/class_test.log.short 2>/dev/null"; _n="class_test.log.short"
    else _cmd="cat /tmp/class_test.log 2>/dev/null"; _n="class_test.log"; fi
    _log=$(ssh_exec "$_cmd" 60)
    if [ -z "$(printf '%s' "$_log" | tr -d '[:space:]')" ]; then
        printf 'Лог пуст.\n'
        return
    fi
    mkdir -p "$RES"
    _f="$RES/${_n}_$(date +%Y%m%d-%H%M%S).txt"
    printf '%s\n' "$_log" > "$_f"
    printf 'Сохранено: %s\n' "$_f"
}

selftest() {
    printf 'SELFTEST version=%s\n' "$APPVER"
    _k=$(extract_kernel)
    printf '%s\n' "$_k" | grep -q 'class_runner.sh' || { printf 'SELFTEST FAIL: нет runner\n'; return 1; }
    [ "$(printf '%s\n' "$_k" | grep -c '^--payload=tls_client_hello')" = "16" ] || { printf 'SELFTEST FAIL: список не 16 стратегий\n'; return 1; }
    printf '%s\n' "$_k" | grep -q '=== конец отчёта ===' || { printf 'SELFTEST FAIL: нет конца отчёта\n'; return 1; }
    printf '%s\n' "$_k" | grep -q 'SCANLEVEL=force' || { printf 'SELFTEST FAIL: нет SCANLEVEL\n'; return 1; }
    printf 'SELFTEST kernel-lines=%s\n' "$(printf '%s\n' "$_k" | wc -l)"
    printf 'SELFTEST OK\n'
    return 0
}

# ---------- приветствие ----------
printf 'TSPU test — standalone клиент v%s (Linux/macOS)\n' "$APPVER"
printf 'Ядро теста (16 стратегий, SCANLEVEL=force) заливается на роутер автоматически.\n'
printf 'Требуется Zapret2 в /opt/zapret2 и curl. На время теста Zapret2 останавливается\n'
printf 'и запускается обратно по завершении. Финальная проверка — в браузере (Инкогнито).\n\n'

if [ "${1:-}" = "selftest" ]; then
    selftest
    exit $?
fi

# ---------- зависимости ----------
command -v ssh >/dev/null 2>&1 || { printf 'ssh не найден.\n'; exit 1; }
if ! command -v expect >/dev/null 2>&1; then
    printf 'expect не найден. Установите:\n'
    printf '  macOS:  встроен (если удалён: brew install expect)\n'
    printf '  Debian/Ubuntu: sudo apt install expect\n'
    printf '  Fedora: sudo dnf install expect\n'
    printf '  Arch:   sudo pacman -S expect\n'
    exit 1
fi

# ---------- адрес ДО пароля ----------
RHOST=$(get_conf host "")
while :; do
    [ -z "$RHOST" ] && RHOST="192.168.1.1"
    printf 'Адрес роутера [Enter = %s, q — выход]: ' "$RHOST"
    read -r _ip
    case "$_ip" in q|Q) printf 'Отменено.\n'; exit 0 ;; esac
    [ -z "$_ip" ] && _ip="$RHOST"
    case "$_ip" in
        *[!0-9A-Za-z.\-]*) printf 'Некорректный адрес.\n'; RHOST=""; continue ;;
    esac
    RHOST="$_ip"
    set_conf host "$RHOST"
    break
done

RUSER=$(get_conf user root)
printf 'Логин [Enter = %s]: ' "$RUSER"
read -r _u
[ -n "$_u" ] && RUSER="$_u" && set_conf user "$RUSER"

printf 'Пароль для %s@%s: ' "$RUSER" "$RHOST"
stty -echo 2>/dev/null
read -r RPASS
stty echo 2>/dev/null
printf '\n'

if ! ssh_exec "true" 15 >/dev/null 2>&1; then
    printf 'Не удалось подключиться к %s@%s (адрес, пароль, сеть?).\n' "$RUSER" "$RHOST"
    exit 1
fi
printf 'Подключено.\n'

# ---------- параметры теста ----------
DOMAINS=$(get_conf domains "www.youtube.com")
printf 'Подсказка: видео — по ОТДЕЛЬНОМУ узлу rr1---sn-….googlevideo.com (DevTools -> Network -> videoplayback).
'
printf 'Домен(ы) для теста через пробел [Enter = %s]: ' "$DOMAINS"
read -r _d
[ -n "$_d" ] && DOMAINS="$_d" && set_conf domains "$DOMAINS"
case "$DOMAINS" in *[!0-9A-Za-z.\ -]*) printf 'Некорректный домен(ы).\n'; exit 1 ;; esac

REPEATS=$(get_conf repeats "3")
printf 'Повторы каждой стратегии 1-5 [Enter = %s]: ' "$REPEATS"
read -r _r
case "$_r" in [1-5]) REPEATS="$_r"; set_conf repeats "$_r" ;; esac

WAIT=$(get_conf wait "2.5")
printf 'Ожидание ответа в секундах [Enter = %s, варианты 2.5/5/8/15]: ' "$WAIT"
read -r _w
case "$_w" in 2.5|5|8|15) WAIT="$_w"; set_conf wait "$_w" ;; esac

# ---------- заливка ядра ----------
printf 'Подготовка ядра теста...\n'
TMPK=$(mktemp)
extract_kernel > "$TMPK"
KSIZE=$(wc -c < "$TMPK")
printf 'Ядро: %s байт. Загрузка...\n' "$KSIZE"
UPRES=""
_sz=""
if test_remote_base64; then
    printf 'Способ: base64.\n'
    UPRES=$(upload_b64 "$TMPK")
    _sz=$(confirm_size "$UPRES" "$KSIZE")
    if [ -z "$_sz" ]; then
        printf 'base64 не подтвердился, пробую текстом (heredoc)...\n'
        UPRES=$(upload_text "$TMPK")
        _sz=$(confirm_size "$UPRES" "$KSIZE")
    fi
else
    printf 'base64 на роутере нет — загружаю текстом (heredoc).\n'
    UPRES=$(upload_text "$TMPK")
    _sz=$(confirm_size "$UPRES" "$KSIZE")
    if [ -z "$_sz" ]; then
        printf 'heredoc не подтвердился, пробую base64...\n'
        UPRES=$(upload_b64 "$TMPK")
        _sz=$(confirm_size "$UPRES" "$KSIZE")
    fi
fi
rm -f "$TMPK"
if [ -z "$_sz" ]; then
    printf 'Загрузка не подтверждена (нет маркера или размер не совпал).\n'
    exit 1
fi
printf 'Ядро загружено: %s байт. Запускаю тест...\n' "$_sz"

# ---------- запуск и прогресс ----------
_pid=$(launch_test "$DOMAINS" "$REPEATS" "$WAIT")
if [ -z "$_pid" ]; then
    printf 'Не удалось запустить тест в фоне.\n'
    exit 1
fi
printf 'Тест запущен (PID %s). Живой вывод (Ctrl+C — прервать наблюдение):\n---\n' "$_pid"
poll_run 40 || true

# ---------- результат ----------
printf '\n--- завершено, забираю логи ---\n'
copy_report
save_log short
save_log full
printf '\nГотово.\n'
exit 0

#__SH_PAYLOAD__#
cat > /tmp/class_runner.sh <<'ZT_RUNNER_EOF'
S=$1
DOM=${2:-www.youtube.com}
REP=${3:-3}
TMO=${4:-2.5}
L=/tmp/class_test.log
A=/tmp/class_report.awk
R=/tmp/class_report.txt
RFULL=/tmp/class_report.txt
SCRIPT_VER="TSPU test 3.1.0 (ядро tspu-class-test v2.2 standalone): 16 стратегий, SCANLEVEL=force"

[ -f "$S" ] || { echo "Не найден файл со списком: $S"; exit 1; }
[ -f /opt/zapret2/blockcheck2.sh ] || { echo "Не найден /opt/zapret2/blockcheck2.sh: Zapret2 не установлен?"; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "Не найден curl: blockcheck2 без него не работает."; exit 1; }
nslookup "$DOM" >/dev/null 2>&1 || echo "ВНИМАНИЕ: $DOM не резолвится. Проверьте DNS и отключите VPN, иначе результат теста будет неверным."

prog() {
	printf '\r  Стратегий проверено: %s из %s, прошло %s. Домен: %s   ' "$1" "$2" "$3" "$4"
}

cat > $A <<'AWK'
function norm(x) { gsub(/\r/, "", x); gsub(/[ \t]+/, " ", x); sub(/^ /, "", x); sub(/ $/, "", x); return x }
NR==FNR { x = norm($0); if (x != "" && substr(x, 1, 1) != "#") { n++; lst[n] = x } next }
/^- curl_test_https_tls1[23] ipv4 / {
  cur = ""
  i = index($0, " : nfqws2 ")
  if (i > 0) {
    head = substr($0, 1, i - 1); s = norm(substr($0, i + 10))
    sub(/^- curl_test_https_/, "", head); split(head, h, " "); p = h[1]
    for (k = 1; k <= n; k++) if (lst[k] == s) { cur = k; key = p SUBSEP k; tot[key] = 0; ok[key] = 0; part[key] = 0; ec[key] = ""; seen = 1 }
  }
  next
}
/^\* / || /^clearing/ || /^!!!!! curl/ { cur = ""; next }
/code=[0-9]+/ {
  if (cur != "") { c = $0; sub(/.*code=/, "", c); sub(/[^0-9].*/, "", c); ec[key] = c }
}

rep == 1 && /^curl: / {
  if (cur != "" && match($0, /with [0-9]+ bytes received/)) { b = substr($0, RSTART + 5, RLENGTH - 20) + 0; if (b > 0) part[key] = 1 }
  next
}
rep == 1 && /^!!!!! AVAILABLE !!!!!/ { if (cur != "") { tot[key] = 1; ok[key] = 1 } next }
rep == 1 && /^UNAVAILABLE/ { if (cur != "") tot[key] = 1; next }
/^\[attempt [0-9]+\]/ {
  if (cur != "") {
    tot[key]++
    if ($0 ~ /AVAILABLE/) ok[key]++
    else if (match($0, /with [0-9]+ bytes received/)) { b = substr($0, RSTART + 5, RLENGTH - 20) + 0; if (b > 0) part[key]++ }
  }
  next
}
END {
  if (!seen) { print "ВНИМАНИЕ: в логе нет строк из вашего списка. Пришлите краткий лог."; exit }
  np = split("tls12 tls13", P, " "); slowany = 0
  for (q = 1; q <= np; q++) {
    p = P[q]; st = ""; fl = ""; sl = ""; det = ""
    for (k = 1; k <= n; k++) {
      key = p SUBSEP k
      if (key in tot && tot[key] > 0) {
        ecs = ""; if (key in ec && ec[key] != "") { c = ec[key]; if (c == 28) ecs = "TLS_TO"; else if (c == 60) ecs = "CERT"; else if (c == 35) ecs = "TLS_ALERT"; else if (c == 56) ecs = "RST"; else if (c == 18) ecs = "EOF"; else ecs = "E" c }
        det = det sprintf(" %d:%d/%d%s%s", k, ok[key], tot[key], (part[key] > 0 ? "~" part[key] : ""), (ecs != "" ? "(" ecs ")" : ""))
        if (ok[key] == tot[key]) st = st " " k
        else if (ok[key] > 0) fl = fl " " k
        else if (part[key] > 0) { sl = sl " " k; slowany = 1 }
      }
    }
    printf "%s стабильно:%s | нестабильно:%s | медленно:%s\n", p, (st == "" ? " нет" : st), (fl == "" ? " нет" : fl), (sl == "" ? " нет" : sl)
    printf "   попытки (строка:успешных/всего, ~N = N попыток, где данные пошли, но не успели загрузиться):%s\n", det
    S[p] = st; F[p] = fl; M[p] = sl; D[p] = det
    # Вердикт класса ТСПУ. Техника и фулинг разделены: 1-6 - нарезка без фейков,
    # 7-10 - голый фейк с разными фулингами (md5/ttl/badsum/SNI), 11-16 - фейк + нарезка.
    dis = ""; spl = ""; fk = ""; cb = ""; cut = ""
    for (k = 1; k <= 16; k++) if (index(st " ", " " k " ") > 0) {
      if (k <= 6) cut = cut " " k
      if (k == 1 || k == 3 || k == 4 || k == 6) dis = dis " " k
      else if (k == 2 || k == 5) spl = spl " " k
      else if (k >= 7 && k <= 10) fk = fk " " k
      else cb = cb " " k
    }
    if (st == "") {
      if (fl != "" || sl != "") V[p] = "не определён (нестабильно/медленно) - повторите с ожиданием 8 с и повторами 5"
      else V[p] = "не определён (не прошло ни одной строки)"
    } else if (dis != "" && spl != "") {
      V[p] = "L0-: нарезка пробивает и без фейков, хватит простого разреза (строки" cut ")"
      if (index(spl, " 2 ") == 0) V[p] = V[p] "; чистый multisplit (2) ТСПУ склеивает - прямому разрезу помогает seqovl (5)"
    }
    else if (dis != "") V[p] = "L0: обратный порядок пробивает, прямой ТСПУ склеивает - достаточно multidisorder (строки" cut ")"
    else if (spl != "") {
      V[p] = "аномалия: прямой разрез пробивает (строки" cut "), а обратный порядок ТСПУ собирает - опирайтесь на multisplit/seqovl"
      if (index(spl, " 2 ") == 0) V[p] = V[p] "; прямой - только с seqovl (5)"
    }
    else if (cb != "") V[p] = "L2: нарезка проходит только вместе с фейком (строки" cb ")"
    else if (fk != "") V[p] = "особый: ТСПУ верит голому фейку (строки" fk "), но режет нарезку"
    else V[p] = "особый: прошла только строка 3 (разрез на границе SLD) - используйте pos=sld"
    nt = ""
    if (fk != "") nt = nt "Строки" fk ": ТСПУ ВЕРИТ фейковому ClientHello (решение принимается по фейку), сервер отбрасывает фейк по фулингу. "
    if (fk == "" && cb != "" && (dis != "" || spl != "")) nt = nt "Голые фейки (7-10) отсекаются: фейк полезен только вместе с нарезкой (прошли" cb "). "
    if (index(st " ", " 3 ") > 0 && dis == "") nt = nt "Разрез на границе SLD (3) проходит без внутреннего - годится pos=sld. "
    if (dis != "" && index(st " ", " 3 ") == 0) nt = nt "Разрез на границе SLD (3) не проходит - работают разрезы внутри слова SLD (midsld) и ведущий байт (pos=1,...). "
    NT[p] = nt
  }
  split("TLS 1.2|TLS 1.3", LBL, "|")
  for (q = 1; q <= np; q++) {
    printf "КЛАСС ТСПУ (%s): %s\n", LBL[q], V[P[q]]
    if (NT[P[q]] != "") printf "   %s\n", NT[P[q]]
  }
  if (rpt != "") {
    split("TLS 1.2|TLS 1.3", LBL, "|")
    for (q = 1; q <= np; q++) {
      p = P[q]
      printf "%s: стабильно:%s | нестабильно:%s | медленно:%s\n", LBL[q], (S[p] == "" ? " нет" : S[p]), (F[p] == "" ? " нет" : F[p]), (M[p] == "" ? " нет" : M[p]) > rpt
    }
    for (q = 1; q <= np; q++) printf "Попытки %s (строка:успешных/всего):%s\n", LBL[q], D[P[q]] > rpt
    for (q = 1; q <= np; q++) {
      printf "КЛАСС ТСПУ (%s): %s\n", LBL[q], V[P[q]] > rpt
      if (NT[P[q]] != "") printf "   %s\n", NT[P[q]] > rpt
    }
    print "Рабочие стратегии (прошли все попытки):" > rpt
    any = 0
    for (k = 1; k <= n; k++) {
      a = index(S["tls12"] " ", " " k " ") > 0; b = index(S["tls13"] " ", " " k " ") > 0
      if (a || b) { printf "%d [%s]: %s\n", k, (a && b ? "TLS 1.2 и 1.3" : (a ? "только TLS 1.2" : "только TLS 1.3")), lst[k] > rpt; any = 1 }
    }
    if (!any) print "нет" > rpt
    close(rpt)
  }
  if (slowany) print "ПОДСКАЗКА: у строк «медленно» соединение установилось и данные пошли, но не успели загрузиться за отведённое время. Это не блокировка. Увеличьте «Ожидание» до 8 с и повторите."
}
AWK

	WAS=0
	pgrep nfqws2 >/dev/null 2>&1 && WAS=1
	CLEANED=0
	BPID=

	cleanup() {
		[ "$CLEANED" = 1 ] && return
		CLEANED=1
		if [ -n "$BPID" ] && kill -0 "$BPID" 2>/dev/null; then
			kill "$BPID" 2>/dev/null
			wait "$BPID" 2>/dev/null
		fi
		[ "$TTY" = 1 ] && echo
		if [ "$WAS" = 1 ]; then
			if /etc/init.d/zapret2 start >/dev/null 2>&1; then
				echo "Zapret2 снова запущен."
			else
				echo "ВНИМАНИЕ: не удалось запустить Zapret2. Выполните вручную: /etc/init.d/zapret2 start"
			fi
		fi
	}
	trap cleanup EXIT
	trap 'cleanup; exit 130' INT TERM HUP

	[ "$WAS" = 1 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1
	cd /opt/zapret2 || exit 1
	CURLV=$(curl -V 2>/dev/null | sed -n 1p)
	NV=""
	for b in ./nfq2/nfqws2 ./nfqws2 "$(command -v nfqws2 2>/dev/null)"; do
		[ -n "$b" ] && [ -x "$b" ] || continue
		NV=$("$b" --version 2>/dev/null | sed -n 1p)
		[ -n "$NV" ] && break
	done

	YA_HTTP=$(curl -skI -o /dev/null -w '%{http_code}' --max-time 8 https://ya.ru/ 2>/dev/null || echo 000)
	YA_HTTP=${YA_HTTP:-000}
	echo "Контроль РФ (эталон, не режется ТСПУ): ya.ru — HTTP ${YA_HTTP}"
	if [ "$YA_HTTP" = "000" ]; then echo "ВНИМАНИЕ: ya.ru недоступен — проблемы с сетью/DNS."; fi

	NLINES=$(grep -cvE '^[[:space:]]*(#|$)' "$S")
	NUMDOM=$(echo "$DOM" | wc -w)
	TOTAL=$(( NLINES * 2 * NUMDOM ))
	T0=$(date +%s)
	DOMNUM=0

	: > $L
	: > $RFULL

	echo "В данный момент производится тестирование сети, пожалуйста подождите (обычно несколько минут)..."

	for CURDOM in $DOM; do
		DOMNUM=$((DOMNUM+1))
		DL=/tmp/class_test.log.d$DOMNUM
		R=/tmp/class_report.d$DOMNUM
		rm -f $R

		BATCH=1 SCANLEVEL=force TEST=custom LIST_HTTPS_TLS12=$S LIST_HTTPS_TLS13=$S DOMAINS="$CURDOM" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 REPEATS=$REP CURL_HTTPS_GET=1 CURL_MAX_TIME="$TMO" ./blockcheck2.sh > $DL 2>&1 &
		BPID=$!
		while kill -0 "$BPID" 2>/dev/null; do
			DONE_D=$(grep -c '^- curl_test_https_tls1[23] .* : nfqws2 ' $DL 2>/dev/null)
			# На один домен идёт NLINES стратегий x 2 протокола:
			# без x2 счётчик застревает на половине (баг «16 из 32»)
			[ "$DONE_D" -gt $(( NLINES * 2 )) ] 2>/dev/null && DONE_D=$(( NLINES * 2 ))
			DONE=$(( (DOMNUM-1) * NLINES * 2 + DONE_D ))
			EL=$(( $(date +%s) - T0 ))
			ELF=$(printf '%d:%02d' $((EL / 60)) $((EL % 60)))
			prog "$DONE" "$TOTAL" "$ELF" "$CURDOM"
			# Статус для LuCI обновляется и при терминальном запуске -
			# иначе страница показывает «Готово» при живом тесте
			sleep 2
		done
		wait "$BPID" 2>/dev/null

		cat $DL >> $L

		NB12=0; NB13=0
		grep -q "curl_test_https_tls12 .*working without bypass" $DL && NB12=1
		grep -q "curl_test_https_tls13 .*working without bypass" $DL && NB13=1

		echo
		echo "=== ИТОГ (домен: $CURDOM, повторов: $REP, ожидание: $TMO с) ==="
		echo "=== ДОМЕН $DOMNUM из $NUMDOM: $CURDOM ===" >> $RFULL
		echo "Тест: $CURDOM, повторов $REP, ожидание $TMO с, IPv4, SCANLEVEL=force" >> $RFULL
		if [ $NB12 = 1 ] && [ $NB13 = 1 ]; then
			echo "Результат: $CURDOM открывается без обхода (стратегии всё равно проверены, SCANLEVEL=force)." > $R
			echo "ВНИМАНИЕ: $CURDOM открывается и без обхода. Сканирование шло в режиме SCANLEVEL=force, стратегии проверены."
			echo "Если тормозит или не грузится видео - дело обычно в видеодомене googlevideo.com, а не в www.youtube.com."
		elif ! grep -q "^\* SUMMARY" $DL; then
			echo "Результат: тест не завершился (в логе нет блока SUMMARY)." > $R
			echo "ТЕСТ НЕ ЗАВЕРШИЛСЯ (в логе нет блока SUMMARY). Пришлите краткий лог."
		else
			awk -v rep="$REP" -v rpt="$R" -f $A $S $DL
			[ -s $R ] || echo "Результат: в логе нет строк из списка." > $R
			if [ $NB12 = 1 ]; then
				echo "TLS 1.2: открывается без обхода (стратегии всё равно проверены, SCANLEVEL=force)."
				echo "TLS 1.2: открывается без обхода (стратегии всё равно проверены)." >> $R
			fi
			if [ $NB13 = 1 ]; then
				echo "TLS 1.3: открывается без обхода (стратегии всё равно проверены, SCANLEVEL=force)."
				echo "TLS 1.3: открывается без обхода (стратегии всё равно проверены)." >> $R
			fi
		fi
		cat $R >> $RFULL
		rm -f $R
	done

	# Краткий лог: весь лог без мусора от curl
	awk '
	  /^More details here:/ { next }
	  /^curl failed to verify/ { next }
	  /^establish a secure connection/ { next }
	  /^how to fix it/ { next }
	  /^$/ { next }
	  /curl: \([0-9]+\)/ && length($0) > 90 {
	    if (match($0, /curl: \([0-9]+\)/)) { print substr($0, 1, RSTART + RLENGTH - 1) " <полный текст ошибки - в class_test.log>"; next }
	  }
	  { print }
	' $L > $L.short

	MODEL=$(cat /tmp/sysinfo/model 2>/dev/null)
	FW=$(. /etc/openwrt_release 2>/dev/null && echo "$DISTRIB_DESCRIPTION ($DISTRIB_ARCH)")
	echo
	echo "=== ОТЧЁТ ДЛЯ issue #1 (скопируйте всё между этими строками) ==="
	echo "Скрипт: ${SCRIPT_VER}"
	echo "Роутер: ${MODEL:-неизвестно}"
	echo "Прошивка: ${FW:-неизвестно}"
	echo "Домены: $DOM"
	echo "curl: ${CURLV:-неизвестно}"
	echo "nfqws2: ${NV:-неизвестно}"
	echo "Контроль РФ (эталон): ya.ru — HTTP ${YA_HTTP}"
	case "$CURLV" in
	  *mbedTLS*|*LibreSSL*)
	    echo "TLS-бэкенд curl без kyber: ClientHello уходит одним пакетом. У браузеров (Chrome/Firefox) hello"
	    echo "двухпакетный (kyber) и другой отпечаток - результаты нарезки переносятся не 1:1. Финальная проверка - в браузере (Инкогнито / Ctrl+F5)."
	    ;;
	esac
	cat $RFULL
	echo "=== конец отчёта ==="
	echo
	echo "Краткий лог: /tmp/class_test.log.short"
	echo "Полный лог: $L"

# Список 16 стратегий создаётся runner-ом (safety: если снаружи перезаписан)

ZT_RUNNER_EOF

cat > /tmp/list_stage1.txt <<'ZT_LIST_EOF'
# --- 1-6: чистая нарезка, БЕЗ фейков (техника в чистом виде) ---
--payload=tls_client_hello --lua-desync=multidisorder:pos=midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=midsld
--payload=tls_client_hello --lua-desync=multidisorder:pos=sld
--payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld:seqovl=5:seqovl_pattern=0x1603030000
--payload=tls_client_hello --lua-desync=multidisorder:pos=midsld:seqovl=midsld-1:seqovl_pattern=0x1603030000
# --- 7-10: голый фейк, разная «дурка» (изолирует фулинг от техники) ---
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_md5:repeats=6
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_autottl=-2,3-20:repeats=6
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:badsum:repeats=6
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_md5:tls_mod=rnd,rndsni,dupsid:repeats=6
# --- 11-16: фейк вместе с нарезкой (комбинации) ---
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_md5:repeats=6 --lua-desync=multisplit:pos=midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_md5:repeats=6 --lua-desync=multidisorder:pos=midsld
--payload=tls_client_hello --lua-desync=fakeddisorder:pos=midsld:tcp_md5
--payload=tls_client_hello --lua-desync=fakedsplit:pos=midsld:tcp_md5
--payload=tls_client_hello --lua-desync=hostfakesplit:tcp_md5
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:badsum:repeats=6 --lua-desync=multidisorder:pos=midsld
ZT_LIST_EOF

sh /tmp/class_runner.sh /tmp/list_stage1.txt www.youtube.com 3 2.5

#__SH_PAYLOAD_END__#
