# ct_live_snapshot.awk — один снимок /proc/net/nf_conntrack для статуса
# GGC-live-монитора. Печатает текущие TCP/443-потоки по реальному IP сервера.
# Вход: cat /proc/net/nf_conntrack (без #SNAP).
# Выход: ip<TAB>fakeip<TAB>flows<TAB>bytes<TAB>state
# Сортировку по bytes делает вызывающая сторона (sort -k4 -nr).

BEGIN {
    print "ip\tfakeip\tflows\tbytes\tstate\tkind"
}

{
    if ($3 != "tcp") next
    nsrc = 0; ndst = 0; ndport = 0
    b2 = 0
    src1 = ""; src2 = ""; dst1 = ""; dport1 = ""
    for (i = 1; i <= NF; i++) {
        if ($i ~ /^src=/) {
            nsrc++
            if (nsrc == 1) src1 = substr($i, 5)
            else if (nsrc == 2) src2 = substr($i, 5)
        } else if ($i ~ /^dst=/) {
            ndst++
            if (ndst == 1) dst1 = substr($i, 5)
        } else if ($i ~ /^dport=/) {
            ndport++
            if (ndport == 1) dport1 = substr($i, 7)
        }
    }
    if (src1 == "" || dst1 == "" || dport1 != "443") next

    is_fake = (dst1 ~ /^198\.1[89]\./)
    fake = is_fake ? dst1 : ""
    kind = "real"
    if (src2 != "" && src2 != dst1) {
        server = src2
    } else {
        server = dst1
        # Нет reply-пары, а dst — fake-IP: это ещё не реальный сервер.
        if (is_fake) kind = "fake"
    }

    np = 0
    for (i = 1; i <= NF; i++) {
        if ($i ~ /^packets=/) np++
        else if ($i ~ /^bytes=/ && np >= 2) b2 = substr($i, 7) + 0
    }
    state = $6
    if (state !~ /^[A-Z_]+$/) state = ""

    key = server SUBSEP kind
    flows[key]++
    bytes[key] += b2
    if (fake != "" && fake_of[key] == "") fake_of[key] = fake
    if (state != "") last_state[key] = state
    ip_of[key] = server
    kind_of[key] = kind
}

END {
    for (key in flows) {
        printf "%s\t%s\t%d\t%d\t%s\t%s\n", ip_of[key], fake_of[key], flows[key], bytes[key], last_state[key], kind_of[key]
    }
}
