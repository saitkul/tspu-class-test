# live_report.awk — итоговый отчёт GGC-live-монитора.
# Вход 1: ct_live_engine.tsv (реальный IP + статистика потоков).
# Вход 2: map.tsv (IP/fake-IP<TAB>узел) из ремапа и sniff.tsv.
# Выход: host<TAB>real_ips<TAB>fake_ips<TAB>flows<TAB>ok<TAB>stalls<TAB>
#        offload<TAB>closed<TAB>gone<TAB>active<TAB>MB_ok<TAB>MB_stall<TAB>
#        fake_only<TAB>verdict<TAB>note
# fake-IP (198.18/15) никогда не попадает в real_ips: это DNS-заглушка.
#
# Связка: сначала fake-IP (original dst), затем реальный IP. Так работает
# и fake-IP DNS (ZeroBlock 198.18/15), и прямой резолв без подмены.

BEGIN { FS = "\t"; file = 0 }

FNR == 1 { file++ }

# Разрешить fake-IP (или список через запятую) в имя узла по карте.
function host_for(x,   n, a, i) {
    if (x == "") return ""
    if (x in ip2host) return ip2host[x]
    n = split(x, a, ",")
    for (i = 1; i <= n; i++)
        if (a[i] in ip2host) return ip2host[a[i]]
    return ""
}

# google()/fakeip() подключаются из google.awk (-f google.awk -f live_report.awk):
# единый список префиксов для живой таблицы, отчёта GGC и Подбора.
# Без него в host=? сваливался весь чужой HTTPS (Telegram, обновления),
# и отчёт врал про «994 потока YouTube» (аудит 3.2.2).

# Списки IP в таблице не должны раздувать строку на пол-экрана.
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

file == 1 {
	if ($1 == "ip") next
	ip = $1
	fake = $2
	ct_flows[ip]   = $3 + 0
	ct_ok[ip]      = $4 + 0
	ct_stalls[ip]  = $5 + 0
	ct_offload[ip] = $6 + 0
	ct_closed[ip]  = $7 + 0
	ct_gone[ip]    = $8 + 0
	ct_active[ip]  = $9 + 0
	ct_bok[ip]     = $10 + 0
	ct_bstall[ip]  = $11 + 0
	ct_seen[ip]    = $14 + 0
	ct_fakeonly[ip] = $15 + 0
	ct_fake[ip]    = fake
	next
}

file >= 2 {
	if (NF < 2 || $1 == "" || $2 == "") next
	if (!($1 in ip2host)) ip2host[$1] = $2
	next
}

END {
	print "host\treal_ips\tfake_ips\tflows\tok\tstalls\toffload\tclosed\tgone\tactive\tMB_ok\tMB_stall\tfake_only\tverdict\tnote"
	for (ip in ct_flows) {
		fake = ct_fake[ip]
		is_fake = (ip ~ /^198\.1[89]\./)
		h = host_for(fake)
		if (h == "" && !is_fake) h = host_for(ip)
		# fake-IP без reply-пары и без SNI — отдельная строка, чтобы не
		# смешивать её с реальными «?» и не выдавать fake-IP за сервер.
		if (h == "" && is_fake) h = "? (fake-IP без SNI)"
		if (h == "") h = "?"

		# Чужой HTTPS без SNI/карты не приписываем YouTube: считаем
		# отдельно и исключаем из ok/stall/МБ. Реальные Google-адреса и
		# fake-IP (DNS-заглушка YouTube) остаются.
		if (h == "?" && !google(ip) && !is_fake) {
			hidden_flows += ct_flows[ip]
			hidden_ok += ct_ok[ip]
			hidden_stalls += ct_stalls[ip]
			continue
		}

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

		# fake-IP никогда не попадает в real_ips: это адрес-заглушка DNS.
		if (!is_fake && !((h, ip) in seen_ip)) {
			seen_ip[h, ip] = 1
			real_ips[h] = real_ips[h] (real_ips[h] == "" ? "" : ",") ip
		}
		if (fake != "" && !((h, fake) in seen_fake)) {
			seen_fake[h, fake] = 1
			fake_ips[h] = fake_ips[h] (fake_ips[h] == "" ? "" : ",") fake
		}
	}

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
		printf "%s\t%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.1f\t%.1f\t%d\t%s\t%s\n", \
			h, cap_ips(real_ips[h], 6), cap_ips(fake_ips[h], 6), flows[h] + 0, ok[h] + 0, stalls[h] + 0, \
			offload[h] + 0, closed[h] + 0, gone[h] + 0, active[h] + 0, \
			bok[h] / 1048576, bstall[h] / 1048576, fake_only[h] + 0, verdict, note
	}
	if (hidden_flows > 0)
		printf "? (скрыто не-YouTube)\t\t\t%d\t%d\t%d\t0\t0\t0\t0\t0.0\t0.0\t0\t-\tчужой HTTPS без SNI/карты — в статистику YouTube не входит\n", \
			hidden_flows, hidden_ok, hidden_stalls
}
