-- ============================================================
--  luci-app-tspu-test: контроллер страницы и RPC-эндпоинтов.
--  Страница - серверный шаблон (test.htm), эндпоинты - текстовые.
--  Ядро: /usr/bin/tspu-test (tspu-class-test v3.0).
-- ============================================================

module("luci.controller.tspu-test", package.seeall)

function index()
	if not nixio.fs.access("/usr/bin/tspu-test") then
		return
	end

	local page = entry({"admin", "services", "tspu-test"},
		template("tspu-test/test"), _("TSPU test"), 65)
	page.dependent = false

	-- Отдельная лёгкая страница для телефона/ТВ (3.2): DNS/TLS/видео
	-- измеряются в браузере устройства, роутер только принимает отчёт.
	local devpage = entry({"admin", "services", "tspu-test", "device"},
		template("tspu-test/device"), _("Проверить устройство"), 66)
	devpage.dependent = true

	-- Read-only эндпоинты (опрос/скачивание) остаются доступны по GET:
	-- их дёргают ссылки и фоновые опросы. Всё, что меняет состояние
	-- (запуск/стоп/запись конфига/файла), объявлено post_on: LuCI требует
	-- POST и CSRF-токен, иначе чужая страница с активной сессией могла
	-- остановить тест или удалить секцию Zapret2 (аудит 3.2.2).
	entry({"admin", "services", "tspu-test", "status"},
		call("action_status")).leaf = true
	entry({"admin", "services", "tspu-test", "start"},
		post_on({}, "action_start")).leaf = true
	entry({"admin", "services", "tspu-test", "stop"},
		post_on({}, "action_stop")).leaf = true
	entry({"admin", "services", "tspu-test", "clearlog"},
		post_on({}, "action_clear")).leaf = true
	entry({"admin", "services", "tspu-test", "log"},
		call("action_log")).leaf = true
	entry({"admin", "services", "tspu-test", "download"},
		call("action_download")).leaf = true
	entry({"admin", "services", "tspu-test", "applyzapret"},
		post_on({}, "action_applyzapret")).leaf = true

	-- Прод-проба
	entry({"admin", "services", "tspu-test", "prodstart"},
		post_on({}, "action_prodstart")).leaf = true
	entry({"admin", "services", "tspu-test", "prodstop"},
		post_on({}, "action_prodstop")).leaf = true
	entry({"admin", "services", "tspu-test", "prodstatus"},
		call("action_prodstatus")).leaf = true
	entry({"admin", "services", "tspu-test", "prodlog"},
		call("action_prodlog")).leaf = true
	entry({"admin", "services", "tspu-test", "prodclear"},
		post_on({}, "action_prodclear")).leaf = true
	-- Валидатор
	entry({"admin", "services", "tspu-test", "valstart"},
		post_on({}, "action_valstart")).leaf = true
	entry({"admin", "services", "tspu-test", "valstop"},
		post_on({}, "action_valstop")).leaf = true
	entry({"admin", "services", "tspu-test", "valstatus"},
		call("action_valstatus")).leaf = true
	entry({"admin", "services", "tspu-test", "vallog"},
		call("action_vallog")).leaf = true
	entry({"admin", "services", "tspu-test", "valclear"},
		post_on({}, "action_valclear")).leaf = true
	entry({"admin", "services", "tspu-test", "valreport"},
		call("action_valreport")).leaf = true
	-- Канарейка
	entry({"admin", "services", "tspu-test", "canarystart"},
		post_on({}, "action_canarystart")).leaf = true
	entry({"admin", "services", "tspu-test", "canarystop"},
		post_on({}, "action_canarystop")).leaf = true
	entry({"admin", "services", "tspu-test", "canarystatus"},
		call("action_canarystatus")).leaf = true
	entry({"admin", "services", "tspu-test", "canarylog"},
		call("action_canarylog")).leaf = true
	entry({"admin", "services", "tspu-test", "profiles"},
		call("action_profiles")).leaf = true
	-- ECH-проба и диагностика DNS/TLS (вкладка «Устройства»)
	entry({"admin", "services", "tspu-test", "ech"},
		post_on({}, "action_ech")).leaf = true
	entry({"admin", "services", "tspu-test", "diag"},
		post_on({}, "action_diag")).leaf = true

	-- Канарейка: очистка лога
	entry({"admin", "services", "tspu-test", "canaryclear"},
		post_on({}, "action_canaryclear")).leaf = true

	-- Подбор (ttcore): узлы, запуск, стоп, статус, отчёт, блок, selftest, кандидаты
	entry({"admin", "services", "tspu-test", "ytnodes"},
		post_on({}, "action_ytnodes")).leaf = true
	entry({"admin", "services", "tspu-test", "ytstart"},
		post_on({}, "action_ytstart")).leaf = true
	entry({"admin", "services", "tspu-test", "ytstop"},
		post_on({}, "action_ytstop")).leaf = true
	entry({"admin", "services", "tspu-test", "ytstatus"},
		call("action_ytstatus")).leaf = true
	entry({"admin", "services", "tspu-test", "ytreport"},
		call("action_ytreport")).leaf = true
	entry({"admin", "services", "tspu-test", "ytblock"},
		call("action_ytblock")).leaf = true
	entry({"admin", "services", "tspu-test", "ytselftest"},
		post_on({}, "action_ytselftest")).leaf = true
	entry({"admin", "services", "tspu-test", "ytcand"},
		call("action_ytcand")).leaf = true
	entry({"admin", "services", "tspu-test", "ytclear"},
		post_on({}, "action_ytclear")).leaf = true
	entry({"admin", "services", "tspu-test", "ytapply"},
		post_on({}, "action_ytapply")).leaf = true
	entry({"admin", "services", "tspu-test", "transport"},
		post_on({}, "action_transport")).leaf = true
	entry({"admin", "services", "tspu-test", "ytremap"},
		post_on({}, "action_ytremap")).leaf = true
	entry({"admin", "services", "tspu-test", "ytremapapply"},
		post_on({}, "action_ytremapapply")).leaf = true
	entry({"admin", "services", "tspu-test", "ytremapoff"},
		post_on({}, "action_ytremapoff")).leaf = true
	entry({"admin", "services", "tspu-test", "ytremapcheck"},
		call("action_ytremapcheck")).leaf = true
	-- Устройства: профиль отпечатка, видео-проба, GGC-live-монитор
	entry({"admin", "services", "tspu-test", "sniprobe"},
		post_on({}, "action_sniprobe")).leaf = true
	entry({"admin", "services", "tspu-test", "rrlistget"},
		call("action_rrlistget")).leaf = true
	entry({"admin", "services", "tspu-test", "rrlistset"},
		post_on({}, "action_rrlistset")).leaf = true
	entry({"admin", "services", "tspu-test", "rrlistclear"},
		post_on({}, "action_rrlistclear")).leaf = true
	entry({"admin", "services", "tspu-test", "profile"},
		call("action_profile")).leaf = true
	entry({"admin", "services", "tspu-test", "profileset"},
		post_on({}, "action_profileset")).leaf = true
	entry({"admin", "services", "tspu-test", "profiletest"},
		post_on({}, "action_profiletest")).leaf = true
	entry({"admin", "services", "tspu-test", "video"},
		post_on({}, "action_video")).leaf = true
	entry({"admin", "services", "tspu-test", "monitor"},
		post_on({}, "action_monitor")).leaf = true
	entry({"admin", "services", "tspu-test", "monitorstatus"},
		call("action_monitorstatus")).leaf = true
	entry({"admin", "services", "tspu-test", "monitorreport"},
		call("action_monitorreport")).leaf = true
	entry({"admin", "services", "tspu-test", "devsave"},
		post_on({}, "action_devsave")).leaf = true
	entry({"admin", "services", "tspu-test", "devreport"},
		call("action_devreport")).leaf = true
end

-- ===== Подбор (ttcore) =====
-- Уникальный суффикс для временных файлов запроса: две вкладки/два админа
-- не должны перезаписывать URL/сценарий друг друга (TOCTOU на /tmp).
local function tmp_token()
	local f = io.open("/dev/urandom", "rb")
	if f then
		local s = f:read(8)
		f:close()
		if s and #s == 8 then
			local t = {}
			for i = 1, #s do t[#t + 1] = string.format("%02x", string.byte(s, i)) end
			return table.concat(t)
		end
	end
	return string.format("%d%d", os.time(), math.random(100000, 999999))
end

function action_ytnodes()
	local http = luci.http
	local sec = tostring(http.formvalue("sec") or "180")
	sec = sec:gsub("[^%d]", "")
	if sec == "" then sec = "180" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test yt nodesbg '%s' 2>&1", sec)))
end

function action_ytstart()
	local http = luci.http
	local sec = tostring(http.formvalue("sec") or "180")
	sec = sec:gsub("[^%d]", "")
	if sec == "" then sec = "180" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test yt auto '%s' 2>&1", sec)))
end

function action_ytstop()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt stop 2>&1"))
end

function action_ytstatus()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt status 2>&1"))
end

function action_ytreport()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt report 2>&1"))
end

function action_ytblock()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt block 2>&1"))
end

function action_ytselftest()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt selftest 2>&1"))
end

function action_ytcand()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt cand 2>&1"))
end

function action_ytclear()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt clear 2>&1"))
end

function action_ytapply()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt apply 2>&1"))
end

-- ===== Транспорт (лайт-матрица, только измерения; фоновый запуск) =====
function action_transport()
	local http = luci.http
	local act = tostring(http.formvalue("act") or "")
	if act ~= "start" then act = "" end
	local cmd = string.format("/usr/bin/tspu-test transport '%s'", act)
	-- --no-stop оставляет Zapret2 включённым на время замера (иначе
	-- транспорт останавливает его и возвращает после прогона).
	if act == "start" and tostring(http.formvalue("nostop") or "") == "1" then
		cmd = cmd .. " '--no-stop'"
	end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(cmd .. " 2>&1"))
end

-- ===== GGC-ремап (dnsmasq; apply перезапускает dnsmasq — краткий DNS-перерыв) =====
function action_ytremap()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt remap gen 2>&1"))
end

function action_ytremapapply()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt remap apply 2>&1"))
end

function action_ytremapoff()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt remap off 2>&1"))
end

function action_ytremapcheck()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test yt remap check 2>&1"))
end

-- ===== Устройства: профиль отпечатка, видео-проба, GGC-live-монитор =====
function action_sniprobe()
	local http = luci.http
	local ip = tostring(http.formvalue("ip") or "")
	local dom = tostring(http.formvalue("domain") or "www.youtube.com")
	if not ip:match("^%d+%.%d+%.%d+%.%d+$") then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid ip")
		return
	end
	if not dom:match("^[A-Za-z0-9%%.%-]+$") then dom = "www.youtube.com" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test sniprobe '%s' '%s' 2>&1", ip, dom)))
end

function action_rrlistget()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test rrlist show 2>&1"))
end

function action_rrlistset()
	local http = luci.http
	local text = tostring(http.formvalue("text") or "")
	if #text > 65536 then text = text:sub(1, 65536) end
	local tmp = "/tmp/tspu_rrlist_in.txt"
	local f = io.open(tmp, "w")
	if not f then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=не удалось открыть временный файл")
		return
	end
	f:write(text)
	if #text == 0 or text:sub(-1) ~= "\n" then f:write("\n") end
	f:close()
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test rrlist addfile '%s' 2>&1", tmp)))
	os.remove(tmp)
end

function action_rrlistclear()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test rrlist clear 2>&1"))
end

function action_profile()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test profile show 2>&1"))
end

function action_profileset()
	local http = luci.http
	local name = tostring(http.formvalue("name") or "")
	if not name:match("^[a-z]+$") or
	   (name ~= "chrome" and name ~= "android" and name ~= "ios" and
	    name ~= "safari" and name ~= "firefox" and name ~= "edge") then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid profile")
		return
	end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test profile set '%s' 2>&1", name)))
end

function action_profiletest()
	local http = luci.http
	local dom = tostring(http.formvalue("domain") or "www.youtube.com")
	if not dom:match("^[A-Za-z0-9%.%-]+$") or #dom > 253 then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid domain")
		return
	end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test profile test '" .. dom .. "' 2>&1"))
end

-- URL videoplayback содержит &, =, % — он НЕ подставляется в shell-строку,
-- а пишется в файл /tmp/tspu_video.url (CLI читает его сам).
function action_video()
	local http = luci.http
	local mode = tostring(http.formvalue("mode") or "")
	if mode == "status" then
		http.prepare_content("text/plain; charset=utf-8")
		http.write(luci.sys.exec("/usr/bin/tspu-test video status 2>&1"))
		return
	end
	local url = tostring(http.formvalue("url") or ""):gsub("%s+", "")
	local host = url:match("^https?://([^/:?#]+)")
	-- Allowlist хоста: иначе украденная сессия LuCI превращает роутер в
	-- SSRF-клиент внутренней сети (аудит 3.2.2). Суффикс, а не подстрока.
	local vok = false
	if host then
		local h = host:lower()
		for _, d in ipairs({ "googlevideo.com", "youtube.com", "ytimg.com", "youtu.be", "ggpht.com" }) do
			if h == d or h:sub(-(#d + 1)) == "." .. d then vok = true; break end
		end
		if h:match("^%d+%.%d+%.%d+%.%d+$") then vok = false end
	end
	if not host or not host:match("^[%w%.%-]+$") or not vok or #url > 8192 then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=видео-проба принимает только googlevideo.com / youtube.com / ytimg.com / youtu.be / ggpht.com (без IP)")
		return
	end
	-- Уникальный файл на запрос: видео-проба запускается фоном и читает URL
	-- позже, поэтому фиксированный /tmp/tspu_video.url давал гонку.
	local vf = "/tmp/tspu_video." .. tmp_token() .. ".url"
	local f = io.open(vf, "w")
	if not f then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=cannot write video temp file")
		return
	end
	f:write(url .. "\n")
	f:close()
	local sec = tostring(http.formvalue("sec") or "20"):gsub("[^%d]", "")
	if sec == "" then sec = "20" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test video start '%s' '%s' 2>&1", sec, vf)))
end

function action_monitor()
	local http = luci.http
	local act = tostring(http.formvalue("act") or "status")
	if act == "start" then
		local sec = tostring(http.formvalue("sec") or "300"):gsub("[^%d]", "")
		if sec == "" then sec = "300" end
		http.prepare_content("text/plain; charset=utf-8")
		http.write(luci.sys.exec(string.format("/usr/bin/tspu-test monitor start '%s' 2>&1", sec)))
	elseif act == "stop" then
		http.prepare_content("text/plain; charset=utf-8")
		http.write(luci.sys.exec("/usr/bin/tspu-test monitor stop 2>&1"))
	elseif act == "clear" then
		http.prepare_content("text/plain; charset=utf-8")
		http.write(luci.sys.exec("/usr/bin/tspu-test monitor clear 2>&1"))
	else
		http.prepare_content("text/plain; charset=utf-8")
		http.write(luci.sys.exec("/usr/bin/tspu-test monitor status 2>&1"))
	end
end

function action_monitorstatus()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test monitor status 2>&1"))
end

function action_monitorreport()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec("/usr/bin/tspu-test monitor report 2>&1"))
end

-- Отчёт «Проверить это устройство» (его присылает браузер телефона).
-- Только текст, без выполнения; ограничение размера.
function action_devreport()
	local http = luci.http
	http.prepare_content("text/plain; charset=utf-8")
	local f = io.open("/tmp/tspu_device_report.txt", "r")
	if not f then
		http.write("Отчёта нет: откройте страницу «Проверить устройство» на телефоне и нажмите «Сохранить на роутере».")
		return
	end
	local data = f:read("*a")
	f:close()
	http.write(data or "")
end

function action_devsave()
	local http = luci.http
	local txt = tostring(http.formvalue("text") or "")
	if #txt > 65536 then txt = txt:sub(1, 65536) end
	local f = io.open("/tmp/tspu_device_report.txt", "w")
	if not f then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=cannot write report")
		return
	end
	f:write(txt)
	f:close()
	http.prepare_content("text/plain; charset=utf-8")
	http.write("state=ok bytes=" .. #txt)
end

local function _dom_ok(dom)
	return dom and dom:match("^[%w%.%-]+$") and not dom:match("^%-")
end

-- ===== Прод-проба =====
function action_prodstart()
	local http = luci.http
	local dom = tostring(http.formvalue("domain") or "")
	if not _dom_ok(dom) then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid domain")
		return
	end
	local dur = tostring(http.formvalue("dur") or "30")
	dur = dur:gsub("[^%d]", "")
	if dur == "" then dur = "30" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test prod start '%s' '%s' 2>&1", dom, dur)))
end

function action_prodstop()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test prod stop 2>&1"))
end

function action_prodstatus()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test prod status 2>&1"))
end

function action_prodlog()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test prod log 2>&1"))
end

function action_prodclear()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test prod clear 2>&1"))
end

-- ===== Валидатор =====
function action_valstart()
	local http = luci.http
	local txt = tostring(http.formvalue("text") or "")
	-- Проверка домена ДО записи файла (ревью 2.5: файл оставался от прошлого ввода)
	local dom = tostring(http.formvalue("domain") or "")
	if not _dom_ok(dom) then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid domain")
		return
	end
	-- Уникальный вход на запрос: две вкладки не перезаписывают стратегию друг
	-- друга между записью файла и чтением его CLI (TOCTOU на /tmp).
	local src = "/tmp/tspu_validate." .. tmp_token() .. ".txt"
	local f = io.open(src, "w")
	if not f then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=cannot write temp file")
		return
	end
	f:write(txt)
	f:close()
	local rep = tostring(http.formvalue("rep") or "2")
	rep = rep:gsub("[^%d]", "")
	if rep == "" then rep = "2" end
	local utls = tostring(http.formvalue("utls") or "0")
	if utls ~= "1" then utls = "0" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test validate start '%s' '%s' '%s' '--src=%s' 2>&1", dom, rep, utls, src)))
end

function action_valstop()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test validate stop 2>&1"))
end

function action_valstatus()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test validate status 2>&1"))
end

function action_vallog()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test validate log 2>&1"))
end

function action_valclear()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test validate clear 2>&1"))
end

function action_valreport()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test validate report 2>&1"))
end

-- ===== Канарейка =====
function action_canarystart()
	local http = luci.http
	local dom = tostring(http.formvalue("domain") or "")
	if not _dom_ok(dom) then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid domain")
		return
	end
	local iv = tostring(http.formvalue("iv") or "300")
	iv = iv:gsub("[^%d]", "")
	if iv == "" then iv = "300" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test canary start '%s' '%s' 2>&1", dom, iv)))
end

function action_canarystop()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test canary stop 2>&1"))
end

function action_canarystatus()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test canary status 2>&1"))
end

function action_canarylog()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test canary log 2>&1"))
end

function action_profiles()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test profiles 2>&1"))
end

function action_canaryclear()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test canary clear 2>&1"))
end

-- ===== ECH-проба =====
function action_ech()
	local http = luci.http
	local dom = tostring(http.formvalue("domain") or "")
	if not _dom_ok(dom) then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid domain")
		return
	end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test ech '%s' 2>&1", dom)))
end

-- ===== Диагностика с роутера: DNS против DoH и TLS/HTTP =====
-- mode=start запускает фоном (диагностика до ~40 с) и сразу отвечает;
-- mode=status отдаёт state=running или готовый отчёт.
function action_diag()
	local http = luci.http
	local mode = tostring(http.formvalue("mode") or "")
	if mode == "status" then
		http.prepare_content("text/plain; charset=utf-8")
		http.write(luci.sys.exec("/usr/bin/tspu-test diag status 2>&1"))
		return
	end
	local act = tostring(http.formvalue("act") or "all")
	if act ~= "dns" and act ~= "tls" then act = "all" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test diag start '%s' 2>&1", act)))
end

-- Белый список скачиваемых логов: никаких подстановок путей из запроса
local LOG_FILES = {
	short  = { path = "/tmp/class_test.log.short", name = "class_test.log.short" },
	full   = { path = "/tmp/class_test.log",       name = "class_test.log" },
	runlog = { path = "/tmp/tspu_test_run.log",    name = "tspu_test_run.log" },
}

function action_download()
	local http = luci.http
	local which = tostring(http.formvalue("which") or "")
	local spec = LOG_FILES[which]
	local h = spec and io.open(spec.path, "r")
	if not h then
		http.status(404, "Not Found")
		http.prepare_content("text/plain; charset=utf-8")
		http.write("Файл лога не найден. Он создаётся после первого запуска теста.")
		return
	end
	local data = h:read("*a")
	h:close()
	if data == "" then
		-- Пустой лог = blockcheck2 ещё пишет (краткий лог появляется в конце прогона).
		-- 200 вместо 404: браузер показывает текст, а не «ошибка»
		http.header("Content-Disposition", 'attachment; filename="' .. spec.name .. '"')
		http.prepare_content("text/plain; charset=utf-8")
		http.write("Лог ещё пишется (идёт проверка адаптивности или завершение прогона) — подождите несколько секунд и скачайте снова.")
		return
	end
	http.header("Content-Disposition",
		'attachment; filename="' .. spec.name .. '"')
	http.prepare_content("text/plain; charset=utf-8")
	http.write(data)
end

local function arg_clean(value, pattern, default)
	value = tostring(value or "")
	if not value:match(pattern) then
		return default
	end
	return value
end

-- Версия пакета: файл кладёт сборщик (build.py / apk mkpkg), содержит, например, 1.1.4
local function pkg_version()
	local f = io.open("/usr/share/tspu-test/version", "r")
	if not f then
		return nil
	end
	local v = f:read("*l") or ""
	f:close()
	if v:match("^%d+[%.%d%-r]*$") then
		return v
	end
	return nil
end

function action_status()
	luci.http.prepare_content("text/plain; charset=utf-8")
	local out = luci.sys.exec("/usr/bin/tspu-test status 2>&1")
	local ver = pkg_version()
	if ver then
		out = out .. "version=" .. ver .. "\n"
	end
	luci.http.write(out)
end

function action_start()
	local http = luci.http
	local dom = tostring(http.formvalue("domain") or "")
	-- Несколько доменов через пробел: проверяем каждый по отдельности
	-- (невалидный домен — ошибка пользователю, а не молчаливая подмена)
	local parts, ok = {}, true
	for w in dom:gmatch("%S+") do
		if not w:match("^[%w%.%-]+$") or w:match("^%-") then ok = false; break end
		parts[#parts + 1] = w
	end
	if not ok or #parts == 0 then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid domain (use letters, digits, dots, dashes)")
		return
	end
	dom = table.concat(parts, " ")
	local rep = arg_clean(http.formvalue("repeats"), "^%d+$", "3")
	local tmo = arg_clean(http.formvalue("wait"), "^%d+%.?%d*$", "2.5")
	-- IPv6-проба: 4-й аргумент CLI "ipv6" - прогон дополнительно по IPv6
	local ip6 = tostring(http.formvalue("ipv6") or "")
	local cmd = string.format("/usr/bin/tspu-test start '%s' '%s' '%s'", dom, rep, tmo)
	if ip6 == "1" then cmd = cmd .. " 'ipv6'" end
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(cmd .. " 2>&1"))
end

function action_stop()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test stop 2>&1"))
end

function action_clear()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test clearlog 2>&1"))
end

function action_log()
	luci.http.prepare_content("text/plain; charset=utf-8")
	luci.http.write(luci.sys.exec("/usr/bin/tspu-test log 2>&1"))
end

-- Применение готовой стратегии в /etc/config/zapret2 (запрос владельца проекта).
-- Сценарий передаётся в /tmp/tspu_apply.script, вся логика - в CLI (applyzapret):
-- валидация, резервная копия, вставка секции перед first-match-wins, uci-валидация.
function action_applyzapret()
	local http = luci.http
	-- Метка: только для лога и команды. Сначала очищаем, потом пишем в лог:
	-- многострочная метка иначе разбавляет /tmp/tspu_apply.log ещё до
	-- проверки (замечание аудита 3.2.2).
	local lbl = tostring(http.formvalue("label") or "tspu-test"):gsub("'", "")
	lbl = lbl:sub(1, 64):gsub("[%c]", "")
	if lbl == "" then lbl = "tspu-test" end
	local lf = io.open("/tmp/tspu_apply.log", "a")
	if lf then lf:write(os.date("%Y-%m-%d %H:%M:%S") .. " apply label=" .. lbl .. "\n") lf:close() end
	local dom = tostring(http.formvalue("domain") or "")
	if dom:match("[^%w%.%-]") then dom = "" end
	local script = tostring(http.formvalue("script") or "")
	if script ~= "@REMOVE@" and (#script < 8 or not script:match("^%-%-")) then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=script empty or does not start with --")
		return
	end
	-- Запрещены метасимволы shell: кавычки, $, ;, &, |, >, скобки, обратная кавычка
	-- (символ '<' разрешён: диапазоны nfqws2 --out-range=<d10 / --in-range=<s5556)
	if script:match("[`$;&|>%(%)'\"]") then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=script contains forbidden characters")
		return
	end
	-- Потолок длины: профиль Zapret2 — это строки nfqws2, реальные сценарии
	-- укладываются в пару килобайт. Без потолка тело POST неограниченного
	-- размера целиком писалось бы в /tmp (переполнение tmpfs роутера).
	if #script > 16384 then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=script too long (max 16384)")
		return
	end
	local hl = tostring(http.formvalue("hostlist") or "")
	if hl ~= "" and not hl:match("^[A-Za-z0-9_.%-]+$") then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=invalid hostlist name")
		return
	end
	-- Уникальная база на запрос: сценарий, hostlist, allow-all и L3 пишутся
	-- рядом и не могут смешаться с параллельным применением из другой вкладки.
	local base = "/tmp/tspu_apply." .. tmp_token()
	local hf = io.open(base .. ".hostlist", "w")
	if hf then hf:write(hl) hf:close() end
	-- Согласие на перехват всего TCP:443 (когда список хостов не выбран):
	-- одноразовый флаг запроса; CLI читает его как --allow-all.
	if hl == "" and tostring(http.formvalue("allow_all") or "") == "1" then
		local af = io.open(base .. ".allow_all", "w")
		if af then af:write("1\n") af:close() end
	end
	-- Фильтр L3 секции: ipv4 | ipv6 | both (по умолчанию ipv4)
	local l3 = tostring(http.formvalue("l3") or "ipv4")
	if l3 ~= "ipv4" and l3 ~= "ipv6" and l3 ~= "both" then l3 = "ipv4" end
	local l3f = io.open(base .. ".l3", "w")
	if l3f then l3f:write(l3) l3f:close() end
	local f = io.open(base .. ".script", "w")
	if not f then
		http.prepare_content("text/plain; charset=utf-8")
		http.write("state=error msg=cannot write temp file")
		return
	end
	f:write(script)
	f:close()
	http.prepare_content("text/plain; charset=utf-8")
	http.write(luci.sys.exec(string.format("/usr/bin/tspu-test applyzapret '%s' '%s' '--base=%s' 2>&1", lbl, dom, base)))
end

