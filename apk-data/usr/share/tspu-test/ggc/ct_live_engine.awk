# ct_live_engine.awk — сэмплер /proc/net/nf_conntrack для GGC-live-монитора.
# Вход: поток снимков, каждый начинается строкой "#SNAP <epoch>".
# Выход (по EOF): агрегаты по РЕАЛЬНОМУ IP сервера + fake-IP (original dst).
#
# Отличие от исследовательского ct_engine.awk: учитывается DNAT/fake-IP.
# Первая пара src/dst — клиент -> fake-IP, вторая — реальный сервер -> клиент.
# Для статистики берём реальный IP сервера (src второй пары), fake-IP
# сохраняем отдельной колонкой, чтобы live_join.awk связал его с SNI.
#
# Требования: POSIX/BusyBox awk; без gawk-расширений.
# Настройки (можно переопределить -v):
#   STALL_SEC=5 OK_BYTES=65536 PROGRESS_BYTES=4096 TLS_MIN_BYTES=3500
#   MEDIA_STALL_MIN=10000

BEGIN {
    if (STALL_SEC == "")        STALL_SEC = 5
    if (OK_BYTES == "")         OK_BYTES = 65536
    if (PROGRESS_BYTES == "")   PROGRESS_BYTES = 4096
    if (TLS_MIN_BYTES == "")    TLS_MIN_BYTES = 3500
    if (MEDIA_STALL_MIN == "")  MEDIA_STALL_MIN = 10000
    now = 0
    have_snap = 0
}

/^#SNAP[ \t]/ {
    if (have_snap) finish_snapshot()
    now = $2 + 0
    have_snap = 1
    next
}

{
    if (!have_snap) next
    line = $0

    # Только TCP/443 и только исходная (первая) пара tuple.
    if ($3 != "tcp") next
    nsrc = 0; ndst = 0; nsport = 0; ndport = 0
    src1 = ""; src2 = ""; dst1 = ""; dst2 = ""; sport1 = ""; dport1 = ""
    for (i = 1; i <= NF; i++) {
        if ($i ~ /^src=/) {
            nsrc++
            if (nsrc == 1) src1 = substr($i, 5)
            else if (nsrc == 2) src2 = substr($i, 5)
        } else if ($i ~ /^dst=/) {
            ndst++
            if (ndst == 1) dst1 = substr($i, 5)
            else if (ndst == 2) dst2 = substr($i, 5)
        } else if ($i ~ /^sport=/) {
            nsport++
            if (nsport == 1) sport1 = substr($i, 7)
        } else if ($i ~ /^dport=/) {
            ndport++
            if (ndport == 1) dport1 = substr($i, 7)
        }
    }
    if (src1 == "" || dst1 == "" || sport1 == "" || dport1 != "443") next

    # fake-IP: original dst из 198.18.0.0/15.
    is_fake = (dst1 ~ /^198\.1[89]\./)
    fake = is_fake ? dst1 : ""

    # Реальный сервер: reply-src (после DNAT). Если reply-пары ещё нет —
    # original dst. Но original dst может быть fake-IP: тогда это НЕ реальный
    # сервер, а поток, у которого ответная пара пока не видна. Помечаем его
    # fake_only и не смешиваем с реальными IP в отчёте.
    fake_only = 0
    if (src2 != "" && src2 != dst1) {
        server = src2
    } else {
        server = dst1
        if (is_fake) fake_only = 1
    }

    # Счётчики: packets= и bytes= идут парами (1 — от клиента, 2 — от сервера).
    np = 0
    for (i = 1; i <= NF; i++) {
        if ($i ~ /^packets=/) {
            np++
            p[np] = substr($i, 9) + 0
        } else if ($i ~ /^bytes=/ && np > 0) {
            b[np] = substr($i, 7) + 0
        }
    }
    p1 = (np >= 1) ? p[1] : 0
    b1 = (np >= 1) ? b[1] : 0
    p2 = (np >= 2) ? p[2] : 0
    b2 = (np >= 2) ? b[2] : 0

    # ipv4 2 tcp 6 <timeout> ESTABLISHED ... — состояние в 6-м поле
    state = $6
    if (state !~ /^[A-Z_]+$/) state = ""
    offload = (index(line, "[OFFLOAD]") > 0)

    # Ключ потока — клиентский 5-tuple (src, sport, original dst), а НЕ сервер.
    # Сервер может появиться позже (когда conntrack покажет reply-пару); если
    # ключ включает server, один поток учитывался бы дважды — сначала как
    # fake-only, потом как реальный. original dst стабилен, поэтому ключ не
    # меняется; он же различает два потока с одним sport на разные адреса.
    key = src1 ":" sport1 "->" dst1
    seen[key] = 1
    last_seen[server] = now
    # Один и тот же fake-IP виден в каждом снимке: список должен быть
    # УНИКАЛЬНЫМ, иначе live_join не найдёт его в карте ytsniff.
    if (fake != "" && !((server SUBSEP fake) in fake_seen)) {
        fake_seen[server SUBSEP fake] = 1
        fake_of[server] = fake_of[server] (fake_of[server] == "" ? "" : ",") fake
    }
    if (!(key in F_ip)) {
        F_ip[key] = server
        F_fake[key] = fake
        F_fakeonly[key] = fake_only
        F_first[key] = now
        nf[server]++
        if (fake_only) fakeonly_n[server]++
    } else if (F_ip[key] != server) {
        # У потока появился реальный сервер. Переносим счётчик потоков,
        # чтобы fake-IP не оставался отдельной «реальной» строкой.
        old = F_ip[key]
        if (nf[old] > 0) nf[old]--
        nf[server]++
        if (F_fakeonly[key] && fakeonly_n[old] > 0) fakeonly_n[old]--
        if (fake_only) fakeonly_n[server]++
        F_fakeonly[key] = fake_only
        F_ip[key] = server
        if (nf[old] <= 0) {
            delete last_seen[old]
            # Последний поток ушёл с fake-IP: строка old больше не выведется,
            # и без переноса накопленная под ней статистика (stall/ok/bytes
            # за период, пока сервер был fake-only) терялась из итогов.
            # Переносить только при nf==0: пока на old есть потоки, перенос
            # был бы повторным для чужих счётчиков. Если реальных серверов
            # за одним fake-IP несколько — статистика приписывается тому, кто
            # ушёл последним (перенос идёт на текущий server): допустимая
            # погрешность диагностики против полной потери строки.
            ok[server] += ok[old];                delete ok[old]
            stalls[server] += stalls[old];        delete stalls[old]
            offload_count[server] += offload_count[old]; delete offload_count[old]
            closed[server] += closed[old];        delete closed[old]
            gone[server] += gone[old];            delete gone[old]
            bytes_ok[server] += bytes_ok[old];    delete bytes_ok[old]
            bytes_stall[server] += bytes_stall[old]; delete bytes_stall[old]
            bytes_gone[server] += bytes_gone[old]; delete bytes_gone[old]
        }
    }

    if (key in F_done) next

    # Классифицируем по текущему серверу (после появления reply-пары).
    srv = (key in F_ip) ? F_ip[key] : server

    if (offload) {
        offload_count[srv]++
        F_done[key] = "offload"
        drop_active(key)
        next
    }
    if (b2 >= OK_BYTES) {
        ok[srv]++
        bytes_ok[srv] += b2
        F_done[key] = "ok"
        drop_active(key)
        next
    }
    if (state ~ /^(TIME_WAIT|CLOSE|FIN_WAIT|LAST_ACK|CLOSE_WAIT)$/) {
        closed[srv]++
        F_done[key] = "closed"
        drop_active(key)
        next
    }

    if (!(key in F_start)) {
        # Поток впервые увиден. b2 может быть уже большим (старт в середине
        # потока) — это учтено выше как ok. Иначе начинаем отслеживать.
        F_start[key] = now
        F_progress[key] = now
        F_rbytes[key] = b2
        F_opkts[key] = p1
        F_grew[key] = 0
        F_b2[key] = b2
        F_b1[key] = b1
        next
    }

    # Обновляем «последнее известное» для статистики.
    if (b2 > F_b2[key]) F_b2[key] = b2
    if (b1 > F_b1[key]) F_b1[key] = b1

    if ((b2 - F_rbytes[key]) >= PROGRESS_BYTES) {
        F_rbytes[key] = b2
        F_progress[key] = now
        F_opkts[key] = p1
        F_grew[key] = 0
        next
    }
    if (p1 > F_opkts[key]) {
        F_grew[key] = 1
        F_opkts[key] = p1
    }
    if ((now - F_progress[key]) < STALL_SEC) next

    stall = 0
    if (state == "SYN_SENT") {
        stall = 1
    } else if (state == "ESTABLISHED" && b1 >= 400) {
        if (b2 < TLS_MIN_BYTES || b2 >= MEDIA_STALL_MIN || F_grew[key])
            stall = 1
    }
    if (stall) {
        stalls[srv]++
        bytes_stall[srv] += b2
        F_done[key] = "stall"
        drop_active(key)
    }
}

# Поток уже классифицирован; его активное состояние больше не нужно.
# F_done/F_ip/F_first живут, пока строка видна в conntrack: это защищает
# от повторного счёта того же потока на следующем снимке.
function drop_active(k) {
    delete F_start[k]
    delete F_progress[k]
    delete F_rbytes[k]
    delete F_opkts[k]
    delete F_grew[k]
    delete F_b2[k]
    delete F_b1[k]
}

function finish_snapshot(   k, ip) {
    # Потоки, исчезнувшие из conntrack без классификации.
    for (k in F_start) {
        if (k in seen) continue
        ip = F_ip[k]
        gone[ip]++
        bytes_gone[ip] += F_b2[k]
        drop_active(k)
        delete F_ip[k]
        delete F_fake[k]
        delete F_first[k]
        delete F_done[k]
    }
    # Классифицированные потоки, исчезнувшие из conntrack. Без очистки
    # F_done 5-tuple, переиспользованный NAT, навсегда остался бы «done».
    for (k in F_done) {
        if (k in seen) continue
        delete F_done[k]
        delete F_ip[k]
        delete F_fake[k]
        delete F_first[k]
    }
    # Снимок закончился: сбрасываем only seen; F_* живут между снимками.
    split("", seen)
}

END {
    if (have_snap) finish_snapshot()

    # Активные на момент остановки — отдельная категория (не ok и не stall).
    for (k in F_start) {
        if (k in F_done) continue
        ip = F_ip[k]
        active[ip]++
        bytes_active[ip] += F_b2[k]
    }

    print "ip\tfakeip\tflows\tok\tstalls\toffload\tclosed\tgone\tactive\tbytes_ok\tbytes_stall\tbytes_active\tbytes_gone\tlast_seen\tfake_only"
    for (ip in last_seen) {
        printf "%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", \
            ip, fake_of[ip], nf[ip] + 0, ok[ip] + 0, stalls[ip] + 0, \
            offload_count[ip] + 0, closed[ip] + 0, gone[ip] + 0, active[ip] + 0, \
            bytes_ok[ip] + 0, bytes_stall[ip] + 0, bytes_active[ip] + 0, \
            bytes_gone[ip] + 0, last_seen[ip] + 0, fakeonly_n[ip] + 0
    }
}
