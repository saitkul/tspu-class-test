# live_join.awk — join ct_live_engine.tsv (по реальному IP) с sniff.tsv
# (host -> fake-IP/real-IP). Вызывать:
#   awk -f live_join.awk ct_stats.tsv sniff.tsv
#
# sniff.tsv: «соединений<TAB>хост<TAB>IP1,IP2» (формат ytsniff).
# Выход: host<TAB>real_ips<TAB>fake_ips<TAB>flows<TAB>ok<TAB>stalls<TAB>
#        offload<TAB>closed<TAB>gone<TAB>active<TAB>bytes_ok<TAB>bytes_stall<TAB>
#        fake_only<TAB>verdict<TAB>note
# fake-IP (198.18/15) никогда не попадает в real_ips: это DNS-заглушка.
#
# Связка: conntrack отдаёт реальный IP (reply-src) и fake-IP (original dst).
# ytsniff видит fake-IP (dst пакета от клиента) и SNI. Поэтому сначала
# ищем host по fake-IP, затем по реальному IP (если fake-IP не используется).

BEGIN { FS = "\t" }

function cap_ips(s, max,   n, a, i, out) {
    if (s == "") return ""
    n = split(s, a, ",")
    out = ""
    for (i = 1; i <= n && i <= max; i++) {
        if (a[i] == "") continue
        out = out (out == "" ? "" : ",") a[i]
    }
    if (n > max) out = out ",+" (n - max)
    return out
}

NR == FNR {
    if ($1 == "ip") next
    ip = $1
    ct_fake[ip]   = $2
    ct_flows[ip]  = $3 + 0
    ct_ok[ip]     = $4 + 0
    ct_stalls[ip] = $5 + 0
    ct_offload[ip]= $6 + 0
    ct_closed[ip] = $7 + 0
    ct_gone[ip]   = $8 + 0
    ct_active[ip] = $9 + 0
    ct_bok[ip]    = $10 + 0
    ct_bstall[ip] = $11 + 0
    ct_seen[ip]   = $14 + 0
    ct_fakeonly[ip] = $15 + 0
    next
}

{
    host = $2
    n = split($3, ips, ",")
    for (i = 1; i <= n; i++) {
        ip = ips[i]
        if (ip == "") continue
        if (!(ip in ip2host)) ip2host[ip] = host
    }
    next
}

END {
    for (ip in ct_flows) {
        fake = ct_fake[ip]
        is_fake = (ip ~ /^198\.1[89]\./)
        h = ""
        if (fake != "" && (fake in ip2host)) h = ip2host[fake]
        else if (ip in ip2host) h = ip2host[ip]
        if (h == "" && is_fake) h = "? (fake-IP без SNI)"
        if (h == "") h = "?"

        flows[h]   += ct_flows[ip]
        ok[h]      += ct_ok[ip]
        stalls[h]  += ct_stalls[ip]
        offload[h] += ct_offload[ip]
        closed[h]  += ct_closed[ip]
        gone[h]    += ct_gone[ip]
        active[h]  += ct_active[ip]
        bok[h]     += ct_bok[ip]
        bstall[h]  += ct_bstall[ip]
        fake_only[h] += ct_fakeonly[ip]
        if (ct_seen[ip] > last[h]) last[h] = ct_seen[ip]

        if (!is_fake && !((h, ip) in seen_ip)) {
            seen_ip[h, ip] = 1
            real_ips[h] = real_ips[h] (real_ips[h] == "" ? "" : ",") ip
        }
        if (fake != "" && !((h, fake) in seen_fake)) {
            seen_fake[h, fake] = 1
            fake_ips[h] = fake_ips[h] (fake_ips[h] == "" ? "" : ",") fake
        }
    }

    print "host\treal_ips\tfake_ips\tflows\tok\tstalls\toffload\tclosed\tgone\tactive\tbytes_ok\tbytes_stall\tfake_only\tverdict\tnote"
    for (h in flows) {
        verdict = "insufficient"
        note = ""
        if (stalls[h] > 0) verdict = "stalling"
        else if (ok[h] > 0) verdict = "healthy"
        else if (offload[h] > 0) verdict = "offload"
        else if (active[h] > 0) verdict = "active"
        if (h == "?") {
            note = "нет SNI (ytsniff не видел поток)"
        } else if (h ~ /^\? \(fake-IP/) {
            note = "fake-IP без reply/SNI"
        }
        if (fake_only[h] > 0 && h !~ /^\?/) {
            note = note (note == "" ? "" : "; ") "часть потоков без реального IP"
        }
        if (stalls[h] > 0) {
            note = note (note == "" ? "" : "; ") "stall: этот IP, варианты 8–11"
        }
        printf "%s\t%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s\n", \
            h, cap_ips(real_ips[h], 6), cap_ips(fake_ips[h], 6), flows[h] + 0, ok[h] + 0, stalls[h] + 0, \
            offload[h] + 0, closed[h] + 0, gone[h] + 0, active[h] + 0, \
            bok[h] + 0, bstall[h] + 0, fake_only[h] + 0, verdict, note
    }
}
