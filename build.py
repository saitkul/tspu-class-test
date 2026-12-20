#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Сборка luci-app-tspu-test: ipk (OpenWrt 23.05/24.10, opkg) и apk v3 (25.x,
через apk mkpkg - см. build_apk.sh), плюс install.sh/uninstall.sh.
Также выполняет статические проверки: JSON, LF-переносы, баланс heredoc/case/fi,
скобок в JS, целостность tar-архивов.
"""
import gzip
import hashlib
import io
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "src"
DIST = ROOT / "dist"

PKG = "luci-app-tspu-test"
VER = "3.1"
REL = ""
# В пакете лежат ELF-бинарники utlscurl/ytsniff для aarch64: Architecture: all
# позволял opkg поставить пакет на любую архитектуру, где они не запустятся.
ARCH = os.environ.get("TSPU_IPK_ARCH", "aarch64_cortex-a53")
# Фиксированные имена ассетов, на которые рассчитан install.sh (aarch64).
IPK_NAME = f"{PKG}_{VER}_aarch64_cortex-a53.ipk"
APK_NAME = f"{PKG}-{VER}.apk"
MAINTAINER = "tspu-class-test community"
DESC = ("TSPU test - определение класса ТСПУ провайдера для Zapret2: тест "
        "механик, генератор и валидатор стратегий, подбор под реальные узлы "
        "YouTube, транспортная диагностика, GGC-live-монитор, профили отпечатков "
        "и проверка устройств. Версия 3.1.")

warn = []
ok = []


def w(msg):
    warn.append(msg)


def good(msg):
    ok.append(msg)


# ---------------------------------------------------------------- data tree
def collect_data():
    files = []
    for p in sorted(SRC.rglob("*")):
        if p.is_file():
            rel = p.relative_to(SRC).as_posix()
            # Гвард: сборочные артефакты в src/ запрещены. История: staging-файлы
            # apk/ipk-попытки 2.7.0 (control.tar.gz + data.tar.gz 3.4МБ + control/
            # debian-binary/postinst/postrm/prerm) остались в корне src/, collect_data
            # пакует ВСЁ дерево — каждый ipk/apk с 2.7.0 нёс вложенную копию архива
            # (3.4 -> 6.7 МБ) и мусор в корень устройства. ФАТАЛЬНО, чтобы не повторить.
            if rel in ("data.tar.gz", "control.tar.gz", "debian-binary", "control",
                       "postinst", "postrm", "prerm") \
                    or rel.endswith((".ipk", ".apk")):
                raise SystemExit("сборочный артефакт в src/: %s — удалите (он раздувает пакет и мусорит на устройстве)" % rel)
            EXEC_SET = {"usr/bin/tspu-test", "usr/bin/utlscurl", "usr/bin/ytsniff",
                        "usr/share/tspu-test/ttcore.sh"}
            mode = 0o755 if rel in EXEC_SET else 0o644
            data = p.read_bytes()
            if rel in ("usr/bin/tspu-test", "usr/share/tspu-test/version",
                       "usr/lib/lua/luci/view/tspu-test/test.htm",
                       "usr/lib/lua/luci/view/tspu-test/device.htm"):
                # Версия хранится в одном месте (VER) и подставляется в CLI,
                # version-файл и заголовок страницы (виден сразу при открытии, без JS)
                data = data.replace(b"@APP_VERSION@", VER.encode())
            files.append((rel, data, mode))
    if not files:
        raise SystemExit("нет файлов в src/")
    return files


def make_tar(entries, gz=True, root_entries=()):
    """entries: [(name_in_tar, bytes|None, mode, uname)]; data=None -> каталог"""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for name in root_entries:
            ti = tarfile.TarInfo(name)
            ti.size = 0
            ti.mtime = 0
            ti.mode = 0o644
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = "root"
            if name == "debian-binary":
                ti.type = tarfile.REGTYPE
                tf.addfile(ti, io.BytesIO(b"2.0\n"))
            else:
                tf.addfile(ti)
        for name, data, mode, uname in entries:
            ti = tarfile.TarInfo(name)
            ti.size = 0
            ti.mtime = 0
            ti.mode = mode
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = uname
            if data is None:
                ti.type = tarfile.DIRTYPE
                tf.addfile(ti)
            else:
                ti.size = len(data)
                tf.addfile(ti, io.BytesIO(data))
    raw = buf.getvalue()
    if gz:
        gzbuf = io.BytesIO()
        with gzip.GzipFile(fileobj=gzbuf, mode="wb", mtime=0) as g:
            g.write(raw)
        return gzbuf.getvalue()
    return raw


def tar_bytes_dir(tree, gz=True):
    """tree: [(relpath, bytes, mode)] -> tar (./prefixed).
    Обязательно включает tar-записи КАТАЛОГОВ: кастомный opkg прошивок RR
    не создаёт отсутствующие каталоги сам (wfopen: No such file or directory)."""
    dirs = set()
    for rel, _, _ in tree:
        parts = rel.split("/")
        for i in range(1, len(parts)):
            dirs.add("./" + "/".join(parts[:i]))
    dir_entries = [(d, None, 0o755, "root") for d in sorted(dirs)]
    file_entries = [(f"./{rel}", data, mode, "root") for rel, data, mode in tree]
    return make_tar(dir_entries + file_entries, gz=gz)


# ---------------------------------------------------------------- checks
def check_static():
    cli = (SRC / "usr/bin/tspu-test").read_bytes()
    if b"\r" in cli:
        w("CLI содержит CR - должен быть LF")
    else:
        good("CLI: LF-only")
    t = cli.decode("utf-8")
    # heredoc: open = [tab]cat ... <<'TAG', close = TAG в столбце 0
    for tag in ("AWK", "EOF"):
        opens = len(re.findall(rf"(?m)^[ \t]*cat [^\n]*<<'{tag}'[ \t]*$", t))
        closes = len(re.findall(rf"(?m)^{tag}[ \t]*$", t))
        if opens != closes:
            w(f"CLI: heredoc {tag}: open={opens} close={closes}")
        else:
            good(f"CLI: heredoc {tag} x{opens} сбалансирован")
    if not re.search(r"(?m)^[ \t]*case\b", t) or not re.search(r"(?m)^[ \t]*esac\b", t):
        w("CLI: case/esac не найдены")
    # if/fi: линейная эвристика не понимает однострочные `if ...; then ...; fi`
    # и вложенные heredoc, поэтому вместо неё — настоящий разбор, если есть чем.
    sh_bin = shutil.which("busybox") or shutil.which("sh")
    if sh_bin:
        try:
            cmd = [sh_bin, "sh", "-n", str(SRC / "usr/bin/tspu-test")] if "busybox" in Path(sh_bin).name.lower() \
                else [sh_bin, "-n", str(SRC / "usr/bin/tspu-test")]
            pr = subprocess.run(cmd, capture_output=True, text=True)
            if pr.returncode == 0:
                good("CLI: sh -n OK")
            else:
                w("CLI: sh -n ошибка: " + (pr.stderr or pr.stdout).strip()[:200])
        except Exception as e:
            w(f"CLI: sh -n не запустился: {e}")
    else:
        print("  [i] CLI: sh -n пропущен (нет sh/busybox в PATH)")
    sc_bin = shutil.which("shellcheck")
    if sc_bin:
        pr = subprocess.run([sc_bin, "-s", "sh", "-S", "error", str(SRC / "usr/bin/tspu-test")],
                            capture_output=True, text=True)
        if pr.returncode == 0:
            good("CLI: shellcheck -S error чист")
        else:
            w("CLI: shellcheck: " + (pr.stdout or pr.stderr).strip()[:200])
    if "SCANLEVEL=force" not in t:
        w("CLI: нет SCANLEVEL=force")
    # усиленный stop (TERM -> K9 blockcheck2) + маркер остановки для LuCI
    for marker in ("pgrep -f '[b]lockcheck2.sh'", "kill -9",
                   "=== ТЕСТ ОСТАНОВЛЕН ПОЛЬЗОВАТЕЛЕМ ==="):
        if marker not in t:
            w(f"CLI: нет {marker} (усиленный stop / маркер остановки)")
    if "multidisorder:pos=midsld" not in t:
        w("CLI: список стратегий не найден")
    if "КЛАСС ТСПУ" not in t:
        w("CLI: нет вердикта")
    for label, jpath in (("menu.d", SRC / "usr/share/luci/menu.d/luci-app-tspu-test.json"),
                         ("acl.d", SRC / "usr/share/rpcd/acl.d/luci-app-tspu-test.json")):
        try:
            json.loads(jpath.read_bytes())
            good(f"{label}: JSON валиден")
        except Exception as e:
            w(f"{label}: JSON НЕ валиден: {e}")
    js = (SRC / "usr/lib/lua/luci/view/tspu-test/test.htm").read_bytes()
    if b"\r" in js:
        w("test.htm содержит CR")
    else:
        good("test.htm: LF-only")
    htm_t = js.decode("utf-8")

    def _check_js_blocks(text, label):
        """Синтаксис каждого <script>-блока. Node — авторитет; pyjsparser —
        запасной; грубая эвристика скобок — только если нет ни того, ни другого."""
        blocks = [b for b in re.findall(r"(?s)<script[^>]*>(.*?)</script>", text) if b.strip()]
        if not blocks:
            w(f"{label}: не найден <script>")
            return
        src = "\n;\n".join(re.sub(r"<%=[\s\S]*?%>", '"X"', b) for b in blocks)
        node = shutil.which("node")
        if node:
            tmp = ROOT / "build" / f"_{label.replace('.', '_')}_js.js"
            tmp.parent.mkdir(parents=True, exist_ok=True)
            tmp.write_text(src, encoding="utf-8")
            pr = subprocess.run([node, "--check", str(tmp)], capture_output=True, text=True)
            if pr.returncode == 0:
                good(f"{label}: JS PARSE-OK (node --check)")
                return
            # ЖЁСТКИЙ СТОП: битый JS = мёртвые вкладки у пользователя
            print(f"СБОЙ СБОРКИ: {label} JS node --check: "
                  + (pr.stderr or pr.stdout).strip()[:600])
            raise SystemExit(1)
        try:
            from pyjsparser import parse as _jsparse
        except ImportError:
            _jsparse = None
        if _jsparse:
            try:
                _jsparse(src)
                good(f"{label}: JS PARSE-OK (pyjsparser)")
                return
            except Exception as e:
                print(f"СБОЙ СБОРКИ: {label} JS PARSE-ERR {e}")
                raise SystemExit(1)
        stripped = re.sub(r"'(?:[^'\\]|\\.)*'|\"(?:[^\"\\]|\\.)*\"|//[^\n]*|/\*.*?\*/",
                          "", src, flags=re.S)
        for a, b in (("{", "}"), ("(", ")"), ("[", "]")):
            if stripped.count(a) != stripped.count(b):
                w(f"{label}: дисбаланс {a}{b}: {stripped.count(a)}/{stripped.count(b)}")
        good(f"{label}: JS-скобки сбалансированы (грубая проверка)")

    _check_js_blocks(htm_t, "test.htm")
    devt = SRC / "usr/lib/lua/luci/view/tspu-test/device.htm"
    if not devt.exists():
        w("device.htm: страница проверки устройства отсутствует")
    else:
        devb = devt.read_bytes()
        if b"\r" in devb:
            w("device.htm содержит CR")
        else:
            good("device.htm: LF-only")
        dev_t = devb.decode("utf-8")
        _check_js_blocks(dev_t, "device.htm")
        for marker in ("devNetTest", "devVideoTest", "devSaveReport",
                       "videoplayback", "ipv6.google.com", "devsave"):
            if marker not in dev_t:
                w(f"device.htm: нет {marker}")
    for marker in ("tspuStart", "tspuCopy", "tspu_status", "tspu_dl_block",
                   "tspu_verdict", "КЛАСС ТСПУ", "googlevideo",
                   "att-part", "tspu_attempts",
                   "admin/services/tspu-test/status", "admin/services/tspu-test/download",
                   "saitkul/tspu-class-test"):
        if marker not in htm_t:
            w(f"test.htm: нет {marker}")
    if "можно несколько через пробел" in htm_t:
        w("test.htm: осталась устаревшая подпись мульти-домена")
    luac = (SRC / "usr/lib/lua/luci/controller/tspu-test.lua").read_bytes()
    if b"\r" in luac:
        w("контроллер содержит CR")
    else:
        good("контроллер: LF-only")
    luac_t = luac.decode("utf-8")
    # Оракул: настоящий Lua-парсинг контроллера (lupa) — ловит «unfinished string»
    try:
        from lupa import LuaRuntime as _LR
        _lua = _LR(unpack_returned_tuples=True)
        _f = _lua.eval("function(s) local f, e = load(s); return f ~= nil, tostring(e) end")
        _ok, _err = _f(luac)
        if _ok:
            good("контроллер: Lua LOAD-OK (lupa оракул)")
        else:
            w(f"контроллер: Lua LOAD-ERR {_err[:200]}")
    except ImportError:
        pass

    # v1.3.0: QUIC из приложения УДАЛЁН (решение владельца: blockcheck2 не
    # поддерживает QUIC, QUIC-тест живёт в standalone-клиентах) — и не должен вернуться
    for gone_q in ("action_quic_start", "action_quic_page", "quic-prepare.sh",
                   "tspu_quic", "quicstart", "quicpage"):
        if gone_q in luac_t:
            w(f"контроллер: остался QUIC-маркер {gone_q!r}")
        if gone_q in htm_t:
            w(f"test.htm: остался QUIC-маркер {gone_q!r}")
    if (SRC / "usr/share/tspu-test/quic_class_test.sh").exists():
        w("в пакете остался quic_class_test.sh (удалён по решению владельца)")
    if (SRC / "usr/share/tspu-test/quic-prepare.sh").exists():
        w("в пакете остался quic-prepare.sh (удалён по решению владельца)")
    # v1.3.0: вкладки + генератор стратегий
    for marker in ("tspu_tabs", "tspu_tab_test", "tspu_tab_gen", "tspuTab",
                   "tspuGenerate", "tspuGenFetch", "tspuGenCopy",
                   "Готовые стратегии для Zapret2", "config strategy 'tspu_test'"):
        if marker not in htm_t:
            w(f"test.htm: нет {marker} (вкладки/генератор)")
    # 1.2.0-3: баннер в начале раннера + этап остановки Zapret2 в лог,
    # заголовок в стиле Zapret2/ZeroBlock (белый титул, подзаголовок, серые вкладки)
    for marker in ("Останавливаю Zapret2 на время теста", "h2.tspu-h1",
                   "tspu-subtitle", ">TSPU test<"):
        if marker not in htm_t and marker not in t:
            w(f"нет {marker} (баннер раннера/заголовок Zapret2-стиль)")
    if t.find("производится тестирование") > t.find("init.d/zapret2 stop"):
        w("CLI: баннер после остановки Zapret2 — лог должен заполняться с первых секунд")
    # 1.2.0-2 по фидбеку владельца: очистка домена, стиль вкладок Zapret2,
    # надпись про логи перенесена вниз, ошибки запуска видны
    for marker in ("tspuCleanDomain", "Не удалось обратиться к роутеру",
                   "Неожиданный ответ запуска", "tspu-active",
                   "Домены для теста", "Тест не отвечает", "tspu-note-italic",
                   "Экспресс-диагностика фильтрации ТСПУ вашего провайдера"):
        if marker not in htm_t:
            w(f"test.htm: нет {marker} (очистка домена/ошибки запуска)")
    if htm_t.count("создаются при запуске теста, очищаются при перезагрузке роутера") != 1:
        w("test.htm: надпись про логи должна быть ровно одна (внизу, в блоке «Полные логи»)")
    if "Файлы логов" in htm_t and "очищаются при перезагрузке" in htm_t.split("Файлы логов")[1].split("Полные логи")[0]:
        w("test.htm: надпись про логи осталась в блоке «Файлы логов»")
    for marker in ("module(", "function index()", "action_status", "action_start", "action_stop",
                   "action_download", "LOG_FILES", "tspu-test status"):
        if marker not in luac_t:
            w(f"контроллер: нет {marker}")
    cli_t = (SRC / "usr/bin/tspu-test").read_bytes().decode("utf-8")
    if "haslog=" not in cli_t:
        w("CLI: нет haslog")
    if '@APP_VERSION@' not in cli_t:
        w("CLI: нет плейсхолдера @APP_VERSION@ - версия уйдёт из-под контроля сборки")
    # .apk собирается отдельным build_apk.sh, который копирует src как есть.
    # Без подстановки версии пакет для OpenWrt 25 унёс бы литерал @APP_VERSION@.
    bapk_t = (ROOT / "build_apk.sh").read_text(encoding="utf-8")
    if "@APP_VERSION@" not in bapk_t or "s/@APP_VERSION@/$VERSION" not in bapk_t:
        w("build_apk.sh: нет подстановки @APP_VERSION@ при сборке .apk")
    else:
        good("build_apk.sh: версия подставляется в .apk (@APP_VERSION@)")
    # Полевой дефект 3.2: «ИТОГ» печатался в начале прогона, и кнопки
    # «Скопировать отчёт»/«Промт» брали незавершённый отчёт на 68/70.
    if "=== ИТОГ (домен:" in t:
        w("CLI: старый заголовок «ИТОГ» в начале прогона (отчёт можно взять раньше времени)")
    for marker in ("=== ПРОГОН (домен:", "=== ИТОГ TSPU TEST ===",
                   "state=done progress=$TOTAL/$TOTAL"):
        if marker not in t:
            w(f"CLI: нет маркера завершения {marker!r}")
    if "V_SABR" not in t or "V_STATE=short" not in t or "V_STATE=empty" not in t:
        w("CLI: видео-проба не различает SABR/короткий/пустой ответ")
    for marker in ("V_STATE=inconclusive", "ump=$V_UMP", "SABR/UMP"):
        if marker not in t:
            w(f"CLI: нет маркера SABR/UMP {marker!r}")
    devt = (SRC / "usr/lib/lua/luci/view/tspu-test/device.htm").read_text(encoding="utf-8")
    for marker in ("MEDIA_ERR_SRC_NOT_SUPPORTED", "SABR/UMP",
                   "Вернуться в «ТСПУ тест»", "info.ump"):
        if marker not in devt:
            w(f"device.htm: нет {marker!r}")
    ttc = (SRC / "usr/share/tspu-test/ttcore.sh").read_text(encoding="utf-8")
    for marker in ("do_recover()", "recover) do_recover", "recover.log"):
        if marker not in ttc:
            w(f"ttcore.sh: нет аварийного восстановления ({marker!r})")
    lrt = (SRC / "usr/share/tspu-test/ggc/live_report.awk").read_text(encoding="utf-8")
    if "fake_only" not in lrt or "is_fake" not in lrt:
        w("live_report.awk: fake-IP не отделён от real_ips")
    # Единый список Google-префиксов: файл ggc/google.awk, без копий regex в
    # live_report.awk, ttcore.sh и tspu-test (аудит 3.2.2, P1).
    gaw = SRC / "usr/share/tspu-test/ggc/google.awk"
    if not gaw.exists():
        w("нет ggc/google.awk - список Google-префиксов не централизован")
    else:
        gaw_t = gaw.read_text(encoding="utf-8")
        if "function google(ip)" not in gaw_t or "function fakeip(ip)" not in gaw_t:
            w("google.awk: нет google()/fakeip()")
        for name, body in (("live_report.awk", lrt), ("ttcore.sh", ttc), ("tspu-test", t)):
            if "74\\.125|173\\.194" in body:
                w(f"{name}: осталась копия Google-префиксов вместо ggc/google.awk")
    cand = SRC / "usr/share/tspu-test/ttcore/candidates.txt"
    if not cand.exists():
        w("нет ttcore/candidates.txt - «Подбор» без отчёта Теста не стартует")
    else:
        ncand = sum(1 for line in cand.read_text(encoding="utf-8").splitlines()
                    if line.strip() and not line.lstrip().startswith("#"))
        if ncand < 9:
            w(f"ttcore/candidates.txt: всего {ncand} стратегий (ожидалось 11)")
    inst = (ROOT / "scripts/install.sh").read_text(encoding="utf-8")
    for marker in ("SHA256SUMS.txt", "verify_pkg", "sha256sum",
                   "IPK_NAME=", "APK_NAME=", '"$REPO/$NAME"'):
        if marker not in inst:
            w(f"install.sh: нет проверки/фиксированного имени {marker!r}")
    acl = json.loads((SRC / "usr/share/rpcd/acl.d/luci-app-tspu-test.json").read_text(encoding="utf-8"))
    acl_read = acl.get("luci-app-tspu-test", {}).get("read", {})
    if "ubus" in acl_read:
        w("ACL: лишний ubus.file (страница ходит только в свои HTTP-эндпоинты)")
    good("CLI: мульти-домен = цикл прогонов (по домену на blockcheck2)")
    good("CLI: версия подставляется сборкой (@APP_VERSION@)")
    for marker in ("for CURDOM in $DOM", "=== ДОМЕН", "DOMAINS=\"$CURDOM\""):
        if marker not in cli_t:
            w(f"CLI: нет мульти-доменного цикла ({marker})")
    if "tspu_domains.txt" in cli_t:
        w("CLI: остался устаревший файл-режим")
    # v1.1.4: кнопки во время теста и версия в LuCI
    for marker in ("elClear.disabled = r", "elCopy.disabled = r", "elPrompt.disabled = r",
                   "@APP_VERSION@", "tspu-subtitle"):
        if marker not in htm_t:
            w(f"test.htm: нет {marker} (кнопки/версия)")
    # v1.2.0: рекомендация в вердикте, промт для нейросети, гид после теста
    for marker in ("РЕКОМЕНДАЦИЯ (", "ПОДСКАЗКА: если сайт открывается"):
        if marker not in t:
            w(f"CLI: нет {marker} (рекомендация готовой стратегии)")
    for marker in ("tspuPrompt", "tspu_reco", "Промт для нейросети",
                   "Что делать после теста", "РЕКОМЕНДАЦИЯ"):
        if marker not in htm_t:
            w(f"test.htm: нет {marker} (рекомендация/промт/гид)")
    # копирование из свежего полного лога + cache-buster
    for marker in ("indexOf('=== ИТОГ')", "конец отчёта ===", "Date.now()"):
        if marker not in htm_t:
            w(f"test.htm: нет {marker} (копирование/лог)")
    # надпись «Статус» и шкала убраны по решению владельца; кнопки — по логу
    for gone in ("Статус: ", "cbi-progressbar", "tspu_progress", "tspu_pct"):
        if gone in htm_t:
            w(f"test.htm: остался убранный элемент {gone!r}")
    for need in ("tspu_status", "=== ТЕСТ ОСТАНОВЛЕН", "В данный момент производится тестирование",
                 "обновлять страницу безопасно", "Полные логи", "state=error msg="):
        if need not in htm_t:
            w(f"test.htm: нет {need[:60]!r} (лог-управление кнопками/подсказки)")
    # авто-повтор УБРАН по решению владельца: только текстовая рекомендация в вердикте
    if "tspu_autoretest" in htm_t or "tspuAutoRetest" in htm_t or "retestUsed" in htm_t:
        w("test.htm: остался механизм авто-повтора (убран по решению владельца)")
    if "повторите тест с ожиданием 8 с и повторами 5" not in htm_t:
        w("test.htm: нет текстовой рекомендации при «не определён»")
    if "elVersion" in htm_t or "tspu_version" in htm_t:
        w("test.htm: остался старый спан версии в статусе (переехал в заголовок)")
    if "pkg_version" not in luac_t or "version=" not in luac_t:
        w("контроллер: нет pkg_version/version= (версия в status)")
    vfile = SRC / "usr/share/tspu-test/version"
    if vfile.exists():
        vt = vfile.read_text(encoding="utf-8").strip()
        if vt == "@APP_VERSION@":
            good("version-файл: плейсхолдер @APP_VERSION@ на месте (подставится сборкой)")
        else:
            w(f"version-файл: содержимое {vt!r} вместо плейсхолдера")
    else:
        w("нет src/usr/share/tspu-test/version - версия не покажется в LuCI")


# ---------------------------------------------------------------- package meta
VER_TAG = f"{VER}-{REL}" if REL else VER
CONTROL = "\n".join([
    f"Package: {PKG}",
    f"Version: {VER_TAG}",
    "Depends: luci-base, curl",
    f"Architecture: {ARCH}",
    f"Maintainer: {MAINTAINER}",
    "Section: luci",
    f"Description: {DESC}",
]) + "\n"

POSTINST = """#!/bin/sh
# При сборке образа (IPKG_INSTROOT задан) скрипты не выполняются
[ -n "${IPKG_INSTROOT}" ] && exit 0
# Зачистка раннеров СТАРОЙ версии (пережили апгрейд: старый PRERM без /proc-скана
# выполнялся до распаковки новых файлов). Любой запущенный canary/prod/validate/
# monitor/transport здесь - от старого пакета; пользователь перезапустит кнопкой.
touch /tmp/tspu_can.stop /tmp/tspu_prod.stop 2>/dev/null
# ttcore (вкладка Подбор): остановить и вернуть Zapret2, если подбор идёт
[ -x /usr/share/tspu-test/ttcore.sh ] && /usr/share/tspu-test/ttcore.sh stop >/dev/null 2>&1
# Фоновые GGC-монитор и транспорт старой версии не должны пережить апгрейд
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test monitor stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test transport stop >/dev/null 2>&1
for p2 in /proc/[0-9]*/cmdline; do
	if grep -qa 'ttcore.sh _run' "$p2" 2>/dev/null; then
		pid2=$(echo "$p2" | sed 's|^/proc/||; s|/cmdline$||')
		kill -9 "$pid2" 2>/dev/null
	fi
done
for p in /proc/[0-9]*/cmdline; do
	# Требуем ИМЯ НАШЕГО CLI: одного аргумента _monitor/_video мало —
	# kill -9 по подстроке убивал чужие процессы при удалении пакета.
	if grep -qa '/usr/bin/tspu-test' "$p" 2>/dev/null && \
	   grep -qaE '_(canary|prod|validate|monitor|diag|video)' "$p" 2>/dev/null; then
		pid=$(echo "$p" | sed 's|^/proc/||; s|/cmdline$||')
		kill -9 "$pid" 2>/dev/null
	fi
done
rm -f /tmp/tspu_can.stop /tmp/tspu_prod.stop 2>/dev/null
# Сброс кэша LuCI + рестарт rpcd: завершает сессию LuCI - панель просит
# свежий вход и отдаёт обновлённый интерфейс (проверенный механизм
# прошлых рабочих сборок; решение владельца проекта)
rm -f /tmp/luci-indexcache* 2>/dev/null
rm -rf /tmp/luci-modulecache/ 2>/dev/null
/etc/init.d/rpcd restart 2>/dev/null
exit 0
"""

PRERM = """#!/bin/sh
[ -n "${IPKG_INSTROOT}" ] && exit 0
# Остановить идущий тест и фоновые прогоны (тест/канарейка/прод-проба/валидация)
# ДО удаления/обновления пакета - иначе старые процессы переживают установку
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test canary stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test prod stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test validate stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test monitor stop >/dev/null 2>&1
[ -x /usr/bin/tspu-test ] && /usr/bin/tspu-test transport stop >/dev/null 2>&1
# Страховка: старые процессы-раннеры могло пережить предыдущее обновление
# (PID-файлы теряют актуальность) - /proc-скан по ОТДЕЛЬНЫМ аргументам
# (cmdline = NUL-разделённые строки, паттерн с пробелом не матчится)
# + стоп-флаги: выжившие циклы сами завершаются
touch /tmp/tspu_can.stop /tmp/tspu_prod.stop 2>/dev/null
# ttcore (вкладка Подбор): остановить и вернуть Zapret2, если подбор идёт
[ -x /usr/share/tspu-test/ttcore.sh ] && /usr/share/tspu-test/ttcore.sh stop >/dev/null 2>&1
for p2 in /proc/[0-9]*/cmdline; do
	if grep -qa 'ttcore.sh _run' "$p2" 2>/dev/null; then
		pid2=$(echo "$p2" | sed 's|^/proc/||; s|/cmdline$||')
		kill -9 "$pid2" 2>/dev/null
	fi
done
for p in /proc/[0-9]*/cmdline; do
	# См. POSTINST: только процессы НАШЕГО CLI, не любой процесс с _video.
	if grep -qa '/usr/bin/tspu-test' "$p" 2>/dev/null && \
	   grep -qaE '_(canary|prod|validate|monitor|diag|video)' "$p" 2>/dev/null; then
		pid=$(echo "$p" | sed 's|^/proc/||; s|/cmdline$||')
		kill -9 "$pid" 2>/dev/null
	fi
done
# При УДАЛЕНИИ (не при обновлении) вернуть Zapret2 и снять GGC-ремап, как
# uninstall.sh. Иначе после `opkg remove` оставались uci-записи googlevideo
# и остановленный нашим инструментом Zapret2.
case "${1:-}" in
upgrade) ;;
*)
	if ! pgrep nfqws2 >/dev/null 2>&1 && [ -f /tmp/tspu_test.was ]; then
		/etc/init.d/zapret2 start >/dev/null 2>&1
	fi
	for A in $(uci -q get dhcp.@dnsmasq[0].address 2>/dev/null); do
		case "$A" in *googlevideo.com*) uci -q del_list dhcp.@dnsmasq[0].address="$A" ;; esac
	done
	uci -q commit dhcp 2>/dev/null
	/etc/init.d/dnsmasq restart >/dev/null 2>&1
	;;
esac
exit 0
"""

POSTRM = """#!/bin/sh
[ -n "${IPKG_INSTROOT}" ] && exit 0
# Подчистить временные файлы теста (/tmp и так чистится при перезагрузке).
# Wildcard по НАШИМ namespace (3.1.2, синхронно с uninstall.sh): поимённый список
# пропускал хвосты, найденные полем: class_test.log.d*.ipv4/.rt, tspu_ytcand.txt,
# tspu_apply.section, tspu_transport.pid/.start, zapret2.backup.*, tspu_val.report?<мусор>
rm -f /tmp/tspu_* /tmp/class_* /tmp/list_stage1.txt /tmp/zapret2.backup.*
rm -rf /tmp/ttcore
exit 0
"""

APK_CONTROL = None  # apk v3 = формат ADB, control-файл не используется (см. build_apk.sh)


def build():
    DIST.mkdir(exist_ok=True)
    files = collect_data()

    data_tree = [(rel, data, mode) for rel, data, mode in files]
    data_tgz = tar_bytes_dir(data_tree, gz=True)

    # ---------- ipk (opkg, OpenWrt 23.05/24.10) ----------
    # ВАЖНО: Routerich/OpenWrt-форк ставит .ipk, который является gzip-tar
    # (debian-binary + control.tar.gz + data.tar.gz). Это подтверждено
    # официальным luci-app-tspu-test_3.0_all.ipk: он тоже gzip-tar, а не ar.
    # ar-вариант их opkg отвергает как Malformed package file.
    # Installed-Size - суммарный размер распакованных файлов данных:
    # LuCI-страница «Пакеты» берёт этот контрол-филд для колонки «Размер»
    installed_size = sum(len(d) for _, d, _ in data_tree)
    ctrl_tree = [
        ("control", (CONTROL + f"Installed-Size: {installed_size}\n").encode(), 0o644),
        ("postinst", POSTINST.encode(), 0o755),
        ("prerm", PRERM.encode(), 0o755),
        ("postrm", POSTRM.encode(), 0o755),
    ]
    control_tgz = tar_bytes_dir(ctrl_tree, gz=True)
    ipk = make_tar(
        [("debian-binary", b"2.0\n", 0o644, "root"),
         ("control.tar.gz", control_tgz, 0o644, "root"),
         ("data.tar.gz", data_tgz, 0o644, "root")],
        gz=True, root_entries=(),
    )
    ipk_name = DIST / f"{PKG}_{VER_TAG}_{ARCH}.ipk"
    ipk_name.write_bytes(ipk)
    good(f"ipk: {ipk_name.name} ({ipk_name.stat().st_size} байт, gzip-tar)")

    # ---------- apk v3 (OpenWrt 25.x, apk-tools 3) ----------
    # apk v3 - это формат ADB: ручная tar-сборка НЕ работает
    # ("file format is invalid or inconsistent"). Собирается только
    # командой `apk mkpkg` (apk-tools 3.x) - см. build_apk.sh.
    # Требуется Linux/WSL с apk-tools 3.x и unshare -r.
    apk_script = ROOT / "build_apk.sh"
    apk_name = DIST / f"{PKG}-{VER_TAG}.apk"
    apk_built = False
    import shutil as _sh
    if _sh.which("wsl") :
        # Пробуем собрать через WSL (если там установлен apk-tools 3.x)
        try:
            data_tmp = ROOT / "build" / "apk-data"
            if (ROOT / "build" / "apk-data").exists():
                _sh.rmtree((ROOT / "build" / "apk-data"))
            for rel, data, mode in data_tree:
                tgt = ROOT / "build" / "apk-data" / rel
                tgt.parent.mkdir(parents=True, exist_ok=True)
                tgt.write_bytes(data)
                os.chmod(tgt, mode)
            # Пути Windows -> WSL: /mnt/c/...
            def _wsl(p):
                s = str(Path(p).resolve()).replace("\\", "/")
                if len(s) > 1 and s[1] == ":":
                    s = "/mnt/" + s[0].lower() + s[2:]
                return s
            wsl_apk = _wsl(ROOT / "build_apk.sh")
            wsl_data = _wsl(ROOT / "build" / "apk-data")
            wsl_out = _wsl(apk_name.parent)
            apk_arch = os.environ.get("TSPU_APK_ARCH", ARCH)
            # Полные pre/post-deinstall берём из PRERM/POSTRM (единый источник
            # с ipk). Иначе apk получал только «tspu-test stop» и не убивал
            # канарейку/прод-пробу/ttcore, а postrm не чистил /tmp/tspu_*.
            apk_scripts = ROOT / "build" / "apk-scripts"
            apk_scripts.mkdir(parents=True, exist_ok=True)
            (apk_scripts / "pre-deinstall").write_bytes(PRERM.encode())
            (apk_scripts / "post-deinstall").write_bytes(POSTRM.encode())
            env_assign = " ".join(
                f"{k}={shlex.quote(str(v))}" for k, v in (
                    ("VERSION", VER),
                    ("ARCH", apk_arch),
                    ("DEPENDS", "luci-base curl"),
                    ("DESCRIPTION", DESC),
                    ("PRE_DEINSTALL_FILE", _wsl(apk_scripts / "pre-deinstall")),
                    ("POST_DEINSTALL_FILE", _wsl(apk_scripts / "post-deinstall")),
                )
            )
            proc = subprocess.run(
                ["wsl", "-e", "bash", "-c",
                 f"apk --version >/dev/null 2>&1 && {env_assign} "
                 f"bash '{wsl_apk}' '{wsl_data}' '{wsl_out}'"],
                capture_output=True, text=True)
            if proc.returncode == 0 and apk_name.exists():
                apk_built = True
                good(f"apk (apk mkpkg через WSL): {apk_name.name}")
            else:
                w("apk: WSL-сборка не удалась — соберите вручную: " + (proc.stderr or proc.stdout or "").strip()[:200])
        except Exception as e:
            w(f"apk: WSL-сборка не удалась: {e}")
    if not apk_built:
        # Кладём скрипт сборки: собирать на Linux/WSL с apk-tools 3.x
        (DIST / "build_apk.sh").write_bytes(apk_script.read_bytes())
        w("apk не собран на этой машине (нет apk-tools 3.x). "
          "Соберите на Linux/WSL: bash build_apk.sh <data-dir> <outdir> — скрипт в dist.")

    # ---------- install.sh / uninstall.sh ----------
    install = ROOT / "scripts" / "install.sh"
    uninstall = ROOT / "scripts" / "uninstall.sh"
    for src, dst in ((install, DIST / "install.sh"), (uninstall, DIST / "uninstall.sh")):
        dst.write_bytes(src.read_bytes())
        good(f"скопирован {dst.name}")
    (DIST / "install.sh").chmod(0o755)
    (DIST / "uninstall.sh").chmod(0o755)

    # ---------- обратные проверки ----------
    with tarfile.open(ipk_name, "r:gz") as tf:
        names = tf.getnames()
        assert "debian-binary" in names and "control.tar.gz" in names and "data.tar.gz" in names, names
        assert tf.extractfile("debian-binary").read() == b"2.0\n"
    with tarfile.open(fileobj=io.BytesIO(data_tgz), mode="r:gz") as tf:
        dn = tf.getnames()
        for must in ("./usr/bin/tspu-test",
                     "./usr/lib/lua/luci/controller/tspu-test.lua",
                     "./usr/lib/lua/luci/view/tspu-test/test.htm",
                     "./usr/lib/lua/luci/view/tspu-test/device.htm",
                     "./usr/share/tspu-test/version",
                     "./usr/share/tspu-test/ggc/ct_live_engine.awk",
                     "./usr/share/tspu-test/ggc/live_report.awk",
                     "./usr/share/tspu-test/ggc/google.awk",
                     "./usr/share/tspu-test/ttcore/candidates.txt",
                     "./usr/share/luci/menu.d/luci-app-tspu-test.json",
                     "./usr/share/rpcd/acl.d/luci-app-tspu-test.json"):
            if must not in dn:
                w(f"ipk data: нет {must}")
        nfiles = sum(1 for m in tf.getmembers() if m.isfile())
        good(f"ipk data: {len(dn)} записей ({nfiles} файлов), все обязательные на месте")
    # apk v3 собирается apk mkpkg (вне этой машины) - обратную проверку tar не делаем


def main():
    check_static()
    build()
    print("\n=== OK ===")
    for m in ok:
        print("  [+] " + m)
    if warn:
        print("\n=== ПРЕДУПРЕЖДЕНИЯ ===")
        for m in warn:
            print("  [!] " + m)
        sys.exit(2)
    print(f"\nГотово. Файлы в: {DIST}")


if __name__ == "__main__":
    main()
