# AGENTS.md — правила работы с проектом TSPU-test (OpenWrt)

Этот файл содержит обязательные правила для coding-агентов, работающих с репозиторием.

## 1. Zapret2 только

- Использовать **только Zapret2 (`nfqws2`)**.
- Zapret1 (`nfqws`) не трогать: не мигрировать его логику вслепую, не добавлять новые зависимости от него, не править его конфиги.
- Если в коде встречается логика Zapret1 — она остаётся как есть, если задача явно не требует её изменения.

## 2. LuCI: POSIX sh (BusyBox ash)

- Shell-скрипты и LuCI-компоненты писать на **POSIX sh**, совместимом с BusyBox ash.
- Запрещено: bash-массивы (`arr=(...)`, `${arr[@]}`); `[[ ... ]]`; `local -n`, `mapfile`, `readarray`, process substitution `<(...)`, brace expansion; `set -o pipefail`.
- Разрешено: `case`, функции, `local` (без `-a`/`-n`), `[ ]`, стандартные BusyBox-утилиты.

## 3. Точечные правки

- Править **точечно**, не переписывать файлы целиком.
- Предпочитать diff-правки (`edit_file_tool`).
- Полная перезапись — только для новых файлов или по явной просьбе пользователя.

## 4. Действуй сразу, без подтверждения

Разрешение на правки и проверки дано по умолчанию — задача считается подтверждённой.

- Не запрашивай подтверждение перед правкой, не выдавай «план на согласование» — делай сразу.
- Остановись и спроси ТОЛЬКО при неоднозначности: файл/якорь не найден, противоречивые данные, задача затрагивает несколько файлов без явного указания.
- После выполнения — короткий отчёт (3–5 строк по шаблону из промта), без «анализа на всякий случай».

## 5. Индексация

Не индексировать проект целиком; искать целенаправленно (файлы, символы, функции).

## 6. BusyBox ash-совместимость (проверено 2026-12-16)

- `src/usr/bin/tspu-test` — чистый POSIX sh, ash-совместим.
- `src/usr/share/tspu-test/ttcore.sh` — чистый POSIX sh.
- Ложные срабатывания: regex `{1,3}`, awk-heredoc `function norm(x)`, POSIX-классы `[[:space:]]`.
- Бинарники `utlscurl`, `ytsniff` — ELF, не скрипты.

## 7. Вердиктная логика (карта, проверено 2026-12-16; номера строк — для apk-data/usr/bin/tspu-test)

- Слой А (класс скана): ~276–345; L0-/L0/аномалия/L2/особый; PRI и рекомендация по TLS 1.2/1.3.
- Слой Б (адаптивность): `do_run` ~578–740 + `rt_champ_ok()` ~133–165.
- Слой В (транспорт): `do_transport()` — в src ~3182–3730; sni/ipdrop/freeze + `+freeze`.
- JS-генератор: `test.htm` — `tspuParseReport` ~1342–1394, `tspuGenerate` ~1381, `isFlap` ~1801, анти-адаптив → вариант 7 (~1753–1774).
- В `src/usr/bin/tspu-test` (~5052 строки) логика та же, номера строк другие — ориентироваться на имена функций.

## 8. Словарь стратегий nfqws2 (проверено 2026-12-16)

- `make_list()` ~1494–1546 (apk-data) — 34 стратегии: 1–6 нарезка, 7–10 голый фейк, 11–16 фейк+нарезка, 17–23 шред/двухсторонние, 24–31 шумовая дробилка, 32–34 HS-приёмы (`--lua-init clone/send`).
- Генератор `test.htm` — 10 вариантов (v1–v8 + communityTemplate 4/2/0).
- Ветка `cand)` ~2003–2070 — 9 базовых + 2 `wssize`-пробы.
- `ttcore.sh` — только валидация строк (~149) и шаблон circular-лестницы (~383–386).

## 9. Бэкап и автооткат (проверено 2026-12-16)

- `applyzapret` (~1616–1630 удаление, ~1675–1677 применение), `removetspu` (~1598–1607) — в apk-data/tspu-test.
- Бэкап: `/tmp/zapret2.backup.<YYYYMMDDHHMMSS>`, ротация до 3 в успешной ветке applyzapret (~1725).
- Вставка: awk вырезает старую `tspu_test` из `$BK` → новая секция в `/tmp/tspu_apply.section` → вставка ПЕРЕД первой `config strategy ` или в конец → `mv`.
- Автооткат — три каскада: script без `--lua-desync` → `cp $BK`+рестарт+exit 1; `uci -q show zapret2` ≠ 0 → `cp $BK`+exit 1; `pgrep nfqws2` до 6 с → не поднялся → `cp $BK`+рестарт+exit 1.
- `removetspu`: бэкап → awk-вырезание блока → `uci show` → при ошибке `cp $BK`+exit 1 → рестарт.
- Риски: дефицит `/tmp` при откате; reboot уничтожает бэкапы; `mv` не атомарен; `uci show` проверяет парсинг, не семантику; параллельные apply с одинаковой меткой времени.

## 10. LuCI ↔ CLI (проверено 2026-12-17)

- RPC-эндпоинты: leaf-энтри под `admin/services/tspu-test/...`; `luci.sys.exec("/usr/bin/tspu-test <cmd> 2>&1")`, text/plain.
- `/tmp`: `STATUS=/tmp/tspu_test.status`, `RUNLOG=/tmp/tspu_test_run.log`, `PIDF=/tmp/tspu_test.pid`; артефакты blockcheck2 — `/tmp/class_test.log`, `/tmp/class_report.txt`.
- `test.htm` polling: `setInterval(update, 3000)` → 2 XHR (`U_STATUS`+`U_LOG`), `parseStatus()` по `^([a-z_]+)=(.*)$`.
- UI: логи в `<textarea id="tspu_log">` (обрезка 700 строк в DOM), статус в `#tspu_status`.
- Кнопки Start/Stop «Тест»-вкладки — по маркерам в логе, не по status-эндпоинту.

## 11. Оптимизации LuCI ↔ CLI (в apk-data; в src НЕ перенесено — открытая задача)

- `tspu-test log [N]`: опциональный N → `tail -n N`; без N/нецифры → `cat`. Валидация `case "${2:-}"` + `*[!0-9]*`.
- `action_log`: `formvalue("lines")`, валидация `^%d+$`.
- `test.htm update()`: `xhr(U_LOG + '?lines=700')`.
- `xhr()`: 4-й параметр `tmoMs` (дефолт 20000), `x.timeout`, `ontimeout` → `abort` + `errCb(0)`, флаг `done`. `tspuApply`/`tspuRemove` — 60000 мс.
- `action_download`: чанки `h:read(16384)` (O(16 КБ)); `nil`/`""` → заглушка; header → prepare_content → write; `h:close()` в конце.
- В `src/` эти оптимизации отсутствуют (см. §12). Перенести отдельной задачей.

## 12. Деревья, канон, сборка (на 2026-12-21)

- **Канон = `src/`** — из него собирается ipk (`build.py` строка 23: `SRC = ROOT / "src"`). Здесь §13–§37 (UI-правки, фиксы). §11 оптимизаций в src НЕТ.
- `apk-data/` — площадка для `build_apk.sh` (apk-tools 3.x). **Перед apk-сборкой синхронизировать: `cp -a src/. apk-data/`**. На 2026-12-21 (после пересборки §35) `apk-data/` синхронизировано с `src` — CLI-only (без `utlscurl`/`ytsniff`). Полный набор бинарников — только в `src/usr/bin/`.
- `build.py`: gzip-tar ipk; env `TSPU_IPK_ARCH` (дефолт `aarch64_cortex-a53`); предупреждения о дисбалансе скобок JS — **ложные**, реальная проверка — JScript-компиляция `<script>`-блока. Проверяет test.htm по маркерам — при смене заголовка/версии маркеры обновлять (§29).
- Сборка ipk — `wsl bash -c 'cd /mnt/d/DOCS/TSPU-test && python3 build.py ...'` (см. §21.1). Предупреждение «apk не собран» — норма, если `apk` не в PATH WSL.
- Бинарники `src/usr/bin/{utlscurl,ytsniff}` — prebuilt Go+UPX ELF, только aarch64. Для не-aarch64 — CLI-only.
- `apk-tools-static` 3.0.12 из Alpine edge в WSL — установлен в `/usr/local/bin/apk` (см. §30, §31).
- Отсутствие `utlscurl`/`ytsniff` graceful: `ttcore.sh:58`, `ttcore.sh:138–139`, `ttcore.sh:424–438`. Опасно **наличие** чужого ELF.
- **Мерж с эталоном закрыт (2026-12-19)**: `C:\Users\studio\...` не существует; найден `C:\Users\DENIS\Desktop\Vibecoding\src\TSPU-test-v3.1\src` — 4826 строк (не 5150). 82/82 функций совпадают; наш `src` — более новый.
- **Бэкап** `D:\DOCS\backup tspu-test.zip` — это **zip-файл** (28 967 173 байт), не папка. PowerShell: `Expand-Archive` → `Copy-Item`. `Get-FileHash` напрямую `...zip\src\...` — не работает.
- **`.git/` в корне** — не трогать без отдельной задачи. В корне также могут быть `MERGE_HEAD`/`MERGE_MSG` — незавершённый merge (§12).

## 13. Выполнено в src (2026-12-17)

- Удалены 15 строк скобочных пояснений в генераторе стратегий. `test.htm` (2893 → 2878 строк). JScript — 0 ошибок. `python3 build.py` — exit 0.

## 14. Выполнено в src (2026-12-18, установлено на роутер)

- Подзаголовок: «Экспресс-диагностика фильтрации ТСПУ вашего провайдера. Версия: @APP_VERSION@» (версия серым).
- Удалён блок `<details>` «О пакете: описание и размер».
- В `.tspu-quote-note` добавлено «Отключите VPN/WARP на время теста.».
- Вкладка «Проверить устройство»: `devpage.dependent = true`; запись `device` удалена из `menu.d`.

## 15. Блокировка кнопок Start/Stop/Clear (выполнено 2026-12-18, подтверждено)

- `test.htm`: id `prod_btn_start/stop/clear`, `val_btn_*`, `can_btn_*`, `mon_btn_start/refresh/stop/clear`, `sel_btn_selftest/nodes/cand/clear`; `*_btn_stop` — `disabled`.
- JS: helper `setRunBtns(prefix, running, extraIds)`; `xget()` — 4-й аргумент `errHook`; Start/Stop/Clear — немедленно + `errHook`.

## 16. Вердикт OpenCode/Deepseek (2026-12-18)

- **Баг 1 (парсер валидатора)** — исправлено §17.
- **Баг 2 (`profileTest`)** — исправлено §20.
- **Мерж** — закрыт (2026-12-19, §12).

## 17. Фикс парсера вердиктов валидатора (2026-12-18)

- `genValFromText(text)`: последняя строка `/^ИТОГ:/` → `ok/flaky/real/error/fail`.
- `genValText(v)`: маппинг для `real`.
- Проверено в UI 2026-12-18. Фикс подтверждён.

## 18. Оптимизация проверок (опыт 2026-12-18–19)

- **Python3 на Windows** — `py.exe` (`C:\Windows\py.exe`). `build.py` — только через WSL.
- **JScript-checker**: `py.exe C:\Users\DENIS\.lmstudio\scratchpads\dd\jsc_check.py <test.htm> <outdir>` → `& cscript.exe //nologo "//E:JScript" "...\check.js"`. JSCRIPT OK (1 blocks).
- **`build.py`**: `wsl bash -c 'cd /mnt/d/DOCS/TSPU-test && python3 build.py > /tmp/b.out 2>&1; echo EXIT=$?; tail -3 /tmp/b.out'` — **одинарные кавычки**.
- **Проверка ipk**: `.sh` в scratchpad (`ipkgrep.sh`), запуск через `wsl bash -c "sed 's/\r$//' .../ipkgrep.sh > /tmp/ipkgrep.sh && bash /tmp/ipkgrep.sh"`.

## 19. Sibling `state=ok` ~1648 — НЕ баг (2026-12-19)

- Одно вхождение `s.indexOf('state=ok') === 0` — строка 1648, `window.profileSave`. `state=ok` в позиции 0 → не трогать.

## 20. Фикс `profileTest` (2026-12-18, подтверждено в UI 2026-12-19)

- Правка: `test.htm` ~1670 — `if (/(?:^|\n)[ \t]*state=ok/.test(s))`. Файл 2915 строк.
- Подтверждено в UI 2026-12-19.

## 21. Environment rules для Bionic

1. **Готовые проверочные скрипты — НЕ пересоздавать**:
   - JScript: `py.exe C:\Users\DENIS\.lmstudio\scratchpads\dd\jsc_check.py <test.htm> <outdir>` → `& cscript.exe //nologo "//E:JScript" "...\check.js"`.
   - ipk-grep: `C:\Users\DENIS\.lmstudio\scratchpads\dd\ipkgrep.sh` → `wsl bash -c "sed 's/\r$//' .../ipkgrep.sh > /tmp/x.sh && bash /tmp/x.sh"`.
   - build: `wsl bash -c 'cd /mnt/d/DOCS/TSPU-test && python3 build.py > /tmp/b.out 2>&1; echo EXIT=$?; tail -3 /tmp/b.out'` (одинарные кавычки!).
2. **PowerShell↔WSL кавычки**: двойные с `$var` — ломаются; одинарные с вложенными `"` — тоже. Простой grep: `wsl bash -c 'grep -n X file'`; альтернация через `-e`; сложное — `py -c "..."` или `.sh` в scratchpad.
3. **Compare-Object** в PowerShell — mojibake для кириллицы; использовать WSL `diff -u`.
4. **Protected folder** `C:\Users\DENIS\.lmstudio\scratchpads\dd` — write-tool заблокирован; правка через `[System.IO.File]::ReadAllText/WriteAllText`.
5. **python3 в PATH Windows нет** — `py.exe`. `python3` (WSL) — только для `build.py`.
6. **Auto-reviewer** — длинные `wsl bash -c` с `$var` разбивать.
7. **Правило**: точечные правки; отчёт 3–5 строк; не пересоздавать готовые скрипты.
8. **System Prompt модели** (Bionic → Библиотека → Параметры моделей по умолчанию → System Prompt): короткий блок Environment rules.
9. **POSIX `read` и EOF без `\n`**: `while IFS= read -r X || [ -n "$X" ]; do ...` — либо `\n` при записи.
10. **`sed -E` в BusyBox**: для парсинга URL — `awk -F/ '{print $3}'` + `awk -F: '{print $1}'`.
11. **`$?` в PowerShell**: использовать **одинарные** кавычки: `wsl bash -c '... echo EXIT=$?'`.
12. **Среда выполнения**: `wsl.exe`, `py.exe`, `cscript.exe` — Windows. На роутере (SSH, ash): `sh -n`, `grep -c`, `ls`, `uci`, `curl`, `tspu-test`, `opkg`.
13. **Отступы в якорях**: `edit_file_tool` матчит по точным отступам (табы).
14. **Чек-лист перед новой функцией**: ТСПУ / безопасность / понятность / без SSH. Если «нет» — не добавлять (§26).
15. **Не давать «блочных» замен** — только однострочные + полная замена функции.
16. **Не использовать `git`** — его нет в PATH. Откат — из бэкапа. `.git/` в корне — см. §12.
17. **`apk-tools` в Ubuntu apt отсутствует** — только `apk-tools-static` из Alpine edge.
18. **Путь бэкапа** — `D:\DOCS\backup tspu-test.zip` — это zip-файл, не папка.
19. **Не ссылаться на параграфы, которых нет в присланном AGENTS.md**.
20. **Промт — в чистом виде**: без `---`, без `**Где**:`, без внешнего fence. В ответе — в блоке text (для кнопки «Копировать»).
21. **PowerShell-скрипты** — по одной строке (многострочные ломаются при вставке).
22. **`apk-tools` в Ubuntu**: `sudo apt install apk-tools` → `Unable to locate package`.
23. **Сборка ipk**: `wsl bash -c 'cd /mnt/d/DOCS/TSPU-test && python3 build.py ...'` — работает. Для apk — копия в `~/tspu-build` + `chmod` (§12).
24. **После отката test.htm из бэкапа** — проверить счётчики §28.4.
25. **`wsl bash -c '...'` — non-interactive**: `.bashrc` не читается → `~/bin/apk` не в PATH. Решение: `sudo cp ~/bin/apk /usr/local/bin/apk` или `export PATH=$HOME/bin:$PATH` внутри команды.
26. **`grep -c` считает строки, а не вхождения** — при сверке числа упоминаний в файле (foolMode и т.п.) использовать `py -c "... s.count('...')"` (вхождения) или `grep -c` (строки) — числа закономерно разные. На 2026-12-20: `foolMode` — 8 строк = 12 вхождений — норма, не баг.
27. **`/tmp` в WSL — tmpfs** (очищается при перезапуске WSL). Бэкапы — в `~/tspu_bins/` (home, ext4) или `/mnt/d/...`. Не в `/tmp`.
28. **PowerShell here-string `'@` / heredoc `<<`** — не работают для генерации .sh. В PS `$s = @'...'@` требует `'@` в колонке 0 и на своей строке (при копировании порядок ломается); heredoc `<<` — синтаксическая ошибка (`<` зарезервирован).
29. **`wsl bash -c '... for A in ...; do ...; done ...'`** — ломается (bash получает `for` и `; done` на разных «строках» из-за переупаковки кавычек). 3 отдельных вызова вместо цикла.
30. **`sudo wsl ...` в PowerShell** — нельзя (`sudo` только в Linux). Правильно: `wsl bash -c 'sudo ...'`.
31. **`Move-Item` и `Select-Object` по одному пути** — при копировании в консоль PS команды иногда склеиваются (`PS C:\...> Get-ChildItem` + `Get-Process` → «Не удается найти позиционный параметр»). Отправлять по одной строке, с пустой строкой-разделителем.
32. **В `D:\DOCS\TSPU-test` есть `.git/`** — не трогать без отдельной задачи. В корне также могут быть `MERGE_HEAD`/`MERGE_MSG` — незавершённый merge (§12).

## 22. Открытые задачи (на 2026-12-21)

- ~~4. Веб-сервер на 443~~ — удалён (§26).
- ~~§28 адаптация универсальных стратегий~~ — выполнено 2026-12-20.
- ~~§29 обновление маркеров build.py~~ — выполнено 2026-12-20.
- ~~Диагностика: 8 vs 12~~ — не баг: `grep -c` (строки) vs `py` (вхождения).
- ~~apk-tools в WSL~~ — установлен в `/usr/local/bin/apk`, 3.0.12.
- ~~§35 Zapret2 v1.0.9 (wssize_fixer, QUIC, адаптивность, per-device)~~ — выполнено 2026-12-21 (§35.3, §37).
- ~~8 пакетов пересобраны 21.12.2026~~ — да (2 aarch64 полных + 3 ipk CLI-only + 3 apk CLI-only; §31.8, §37).
- ~~SHA256SUMS.txt пересобран~~ — 8 строк, новые хеши (21.12.2026, §37).
- ~~CHANGELOG-3.0-to-3.1.md обновлён~~ — §19 «Правки 21.12.2026» добавлен.
- ~~Синхронизация `apk-data ← src`~~ — выполнена (CLI-only, без бинарников).
- **Уборка каталога `D:\DOCS\TSPU-test\`** — 20.12.2026 (§33). Часть перенесена пользователем; оставшиеся 7 позиций — промт для Bionic.
- **GitHub Release v3.1** — пользователь перезаливает файлы вручную (8 пакетов + CHANGELOG + SHA256SUMS). Файлы обновлены 21.12.2026 (§37).
- **`.git/` в корне** — незавершённый merge (§12). Отдельная задача; в уборке не трогать.
- **Тестирование сообществом** — только aarch64 проверен владельцем; попросить сообщество протестировать CLI-only (`mipsel_24kc`, `arm_cortex-a7`, `arm_cortex-a15`): Тест, Транспорт, Генератор, Канарейка, Прод-проба, Валидатор (без uTLS).
- **Перенести §11 (оптимизации LuCI) в `src`** — отдельной задачей.
- UX: кнопка «Очистить» в «Ручных rr-узлах» — переименовать.
- `tspu-test diag dns` при отсутствии `nodes.txt` — `[ -s ]`.

Закрыто 2026-12-18–21:
- §17, §19, §20, §13–§15 — подтверждено.
- §24 (trailing newline), §25 задачи 1–3 — выполнено.
- §26 задача 4 — отменена.
- §28 (адаптация универсальных) — выполнено, счётчики: communityTemplate 1, foolOpt 3, badsumOk 5, foolMode 12 (вхождений = 8 строк), foolNote 3; JScript OK.
- §29 (маркеры build.py) — выполнено; счётчики: Класс-тест 0, версия: v 0, Экспресс 1, tspu-subtitle 2; `build.py` EXIT=0.
- §28.5 — генератор проверен на реальном отчёте: класс **L0-**, `multidisorder:pos=midsld` — AVAILABLE (TLS 1.2 и 1.3); `fool=badsum` выбран правильно; универсальные 8–11 — страховка.
- §31 — 8 пакетов собраны (2 aarch64 полных + 3 ipk CLI-only + 3 apk CLI-only).
- §30 — apk-tools установлен в `/usr/local/bin/apk` (3.0.12).
- §33 — уборка каталога: часть выполнена пользователем (7 позиций перенесены), оставшиеся 7 — Bionic.
- **§35 (2026-12-21)** — 4 блока в `o.push` (wssize_fixer, QUIC, адаптивность, per-device) вставлены в `tspuGenerate` между `o.push('... 8–10)')` и `/* Применение в Zapret2 ... */`. Счётчики: `_hFz: 2, _hQuic: 2, _hAdapt: 2, _hDev: 2, wssize_fixer: 3` (все 3 — внутри нового блока). JSCRIPT OK (1 blocks). pushVar не тронут (wssize_fixer — только текст, не кнопка).
- **§37 (2026-12-21)** — 8 пакетов пересобраны после §35 (build8.sh; ipk EXIT=2 — ложные warnings, apk EXIT=0; файлы созданы, размеры: 2.5M / 176–178K); SHA256SUMS.txt пересобран (8 строк, новые хеши).

## 23. Как давать задачи Bionic

1. **Дробить**: один промт = один файл/шаг. Максимум ~80 строк. **Причина — §36 (QWEN4 35B A3B — медленная, CPU-only, 5–10 tok/s).**
2. **Точные якоря** — 2–3 строки из файла.
3. **Готовый код** — Bionic вставляет.
4. **Не давать читать файлы целиком.**
5. **Проверки — готовыми скриптами** (§18, §21).
6. **Авто-ревьюер** — разбивать длинные команды.
7. **§4** — действовать сразу.
8. **Отчёт** — 3–4 строки по шаблону.
9. **Проверочные команды** — §21.2.
10. **Где выполнять**: Bionic — LM Studio (Windows). `wsl`/`py`/`cscript` — PowerShell. `sh -n`, `grep`, `tspu-test`, `uci`, `curl`, `opkg` — SSH.
11. **Однострочные замены** — не «блоки».
12. **Промт в чистом виде** — без обёрток.
13. **PowerShell-команды — по одной строке.**
14. **Не предполагать наличие** `git`/`apk-tools`/`apktool`/`java`.
15. **В ответе промт — в блоке text** (для кнопки «Копировать»).

## 24. Root cause ручных rr-узлов (2026-12-19): trailing newline — ЗАКРЫТО

**Причина**: controller `action_rrlistset` писал tmp без `\n`; `addfile` читал `while IFS= read -r RA; do ...`.
**Фикс**: controller — `f:write("\n")`; CLI — `while IFS= read -r RA || [ -n "$RA" ]; do`.
**Проверено 2026-12-19**. Закрыто.

## 25. Новые функции из YT-DPI/tspu-checker (план 2026-12-19)

| # | Функция | Вкладка | Файлы | Статус |
|---|---|---|---|---|
| 1 | Детальные коды ошибок TLS | «Транспорт» | `src/usr/bin/tspu-test` | ✅ 2026-12-19 |
| 2 | Контрольная группа ya.ru | «Транспорт» | `src/usr/bin/tspu-test` | ✅ 2026-12-19 |
| 3 | Кнопка «SNI-проба» | «Транспорт» | CLI + controller + test.htm | ✅ 2026-12-19 |
| 4 | Веб-сервер на 443 | «Устройства» | CLI + controller + test.htm | ❌ удалено (§26) |

## 26. Задача 4 — веб-сервер на 443: ОТМЕНЕНА И УДАЛЕНА (2026-12-19)

**Причины**: не связана с ТСПУ; опасна (uhttpd → потеря LuCI); непонятна обычному пользователю; нарушение §15.

**Удалено**: CLI `web443_cli`, ветка `web443)`; controller entry `web443` + `action_web443`; UI `U_WEB443`, секция, `window.web443Run`.

**Проверки после удаления** (пользователь, Windows PowerShell — по одной команде):

    py -c "s=open(r'D:\DOCS\TSPU-test\src\usr\bin\tspu-test',encoding='utf-8').read(); print('web443:', s.count('web443'))"
    py -c "s=open(r'D:\DOCS\TSPU-test\src\usr\lib\lua\luci\controller\tspu-test.lua',encoding='utf-8').read(); print('web443:', s.count('web443'))"
    py -c "s=open(r'D:\DOCS\TSPU-test\src\usr\lib\lua\luci\view\tspu-test\test.htm',encoding='utf-8').read(); print('web443:', s.count('web443'), 'U_WEB443:', s.count('U_WEB443'), 'web443Run:', s.count('web443Run'))"
    wsl bash -c 'sh -n /mnt/d/DOCS/TSPU-test/src/usr/bin/tspu-test && echo SH_OK'
    wsl bash -c 'luac5.4 -p /mnt/d/DOCS/TSPU-test/src/usr/lib/lua/luci/controller/tspu-test.lua && echo LUAC_OK'

Ожидается: везде 0; SH_OK; LUAC_OK. JScript — JSCRIPT OK (1 blocks).

## 27. Технические детали Zapret2 (по manual.md и PDF, 2026-12-20)

**Источник**: `manual.md`, `zapret2_detailed_manual.pdf`, `Blockcheck2_RR_for_dummers R5.pdf`, `zapret2-finder_full_manual.pdf`.

### 27.1. Payload-типы
TCP: `http_req`, `http_reply`, `tls_client_hello`, `tls_server_hello`, `xmpp_*`, `mtproto_initial`, `bt_handshake`.  
UDP: `quic_initial`, `wireguard_*`, `dht`, `utp_bt_handshake`, `discord_ip_discovery`, `stun`, `dns_*`, `dtls_*`.  
ICMP: `ipv4`, `ipv6`, `icmp`. Особые: `empty`, `unknown`, `all`, `known`.

### 27.2. Range-режимы
`a`/`x`/`n`/`d`/`b`/`s`/`p`. Формат: `-s34228`, `-s5556`, `d1-p5000`, `a-d10`.

### 27.3. Маркеры позиций
Абсолютные (число; `-1` — последний байт). Относительные: `method`, `host`, `endhost`, `sld`, `endsld`, `midsld`, `midsld+N`, `sniext`, `sniext+N`, `extlen`.

### 27.4. `tls_mod`
`rnd`, `rndsni`, `sni=domain.com`, `dupsid`, `padencap`, `none`.

### 27.5. Ключевые lua-desync функции
- `fake`, `rst`
- `multisplit`, `multidisorder` (pos, seqovl, seqovl_pattern, blob, optional, nodrop)
- `fakedsplit`, `fakeddisorder` (+ nofake1..4, pattern)
- `hostfakesplit`, `tcpseg`, `syndata`, `tls_client_hello_clone`, `oob`
- `wsize`, `wssize`, `wssize_fixer` (требует `--wf-tcp-empty` / `NFQWS2_PORTS_TCP_KEEPALIVE`)
- `udplen`, `dht_dn`, `send` (delay), `drop`, `pktmod`
- `http_hostcase`, `http_domcase`, `http_methodeol`, `http_unixeol`
- `synack`, `synack_split` (mode=syn|synack|acksyn)

### 27.6. Оркестраторы
- **`circular`** — `fails`, `time`/`maxtime`, `retrans`, `reset`, `nld`. **На установке пользователя рабочие `time=60`, `nld=2`** (подтверждено `ttcore.sh`). НЕ менять.
- `repeater`, `condition`, `per_instance_condition`, `stopif`.
- iff: `cond_true`, `cond_false`, `cond_random`, `cond_payload_str`, `cond_tcp_has_ts`, `cond_lua`.

### 27.7. Стандартные блоки опций
direction, payload, fooling (ip_ttl, ip_autottl, tcp_md5, tcp_seq, tcp_ack, tcp_flags_set, fool и др.), reconstruct (badsum, keepsum), rawsend (repeats, fwmark, ifout), ipid, ipfrag.

### 27.8. Блобы
`fake_default_tls`, `fake_default_http`, `fake_default_quic`. `--blob=<имя>:[+ofs]@<filename>|0xHEX`.

### 27.9. Sandbox и `--interpreter`
- Linux: `cap_net_raw`, `cap_net_admin`, `NO_NEW_PRIVS`, seccomp.
- При `--applist` sandbox расслабляется (`CAP_DAC_READ_SEARCH`).
- `--writable[=<dir>]` → `env WRITABLE`.
- `--interpreter` — без перехвата и песочницы; `linenoise` + часть `luaposix`. `EXEDIR`, `EXE`.

### 27.10. `--ipcache-hostname` и `--server`
- `--ipcache-hostname`, `--ipcache-lifetime` (деф. 2 ч); DNS udp/53; Windows — `--wf-udp-in=53`, `--wf-filter-lan=0`, `--wf-filter-loopback=0`.
- `--server`: инвертирует направления; ipset по dst (out) / src (in) — в клиентском; наоборот — в серверном.

## 28. Генератор стратегий: адаптация универсальных (выполнено 2026-12-20)

### 28.1. Что сделано
- `communityTemplate(dose, nofake, fool)` — `fool`: `badsum` | `md5` | `none`. В `md5` — `:tcp_md5:` вместо `:badsum:`; при `none` — без фейков.
- В `tspuGenerate`: `badsumOk` (20, 21, 24–31), `tcpMd5Ok` (13–15), `cloneOk` (33); `foolMode = badsumOk ? 'badsum' : (tcpMd5Ok ? 'md5' : 'none')`.
- `foolNote` — подпись pushVar 8/9.
- `o.push` 8/9 содержат `fool=<mode>`; `pushVar(8/9, ...)` — с `foolNote`; `pushVar(10, communityTemplate(0, true, 'none'))`.
- Перед `11. Универсальная-2` — предупреждение при `!badsumOk && !tcpMd5Ok && !cloneOk`.
- `universalLadder2`, ветка флапа — не тронуты.

### 28.2. Проверка (2026-12-20, PowerShell)

    py -c "s=open(r'D:\DOCS\TSPU-test\src\usr\lib\lua\luci\view\tspu-test\test.htm',encoding='utf-8').read(); print('communityTemplate:', s.count('function communityTemplate'), 'foolMode:', s.count('foolMode'), 'foolOpt:', s.count('foolOpt'), 'badsumOk:', s.count('badsumOk'), 'foolNote:', s.count('foolNote'))"

Ожидается: `communityTemplate: 1, foolMode: 12 (вхождений = 8 строк), foolOpt: 3, badsumOk: 5, foolNote: 3`. JScript: `JSCRIPT OK (1 blocks)`.

### 28.3. Проверка в UI
LuCI → TSPU test → «Генератор стратегий» → вставить отчёт → «Сгенерировать стратегии». Ожидается: `8. Универсальная (доза 4, fool=…):`; кнопки «Вариант 8/9» с подписью режима; предупреждение, если ни один из badsum/tcp_md5/clone не прошёл.

### 28.4. Проверка на роутере (2026-12-20) — 8 строк = 12 вхождений
- В `src` — `foolMode` 12 вхождений (8 строк: `var foolMode`, pushVar 8/9 — по 2 вхождения в строке, o.push 8/9, else, o.concat).
- На роутере `grep -c 'foolMode'` → 8 (строк) — совпадает с 12 вхождениями (§21.26). Пакет установлен правильно (`luci-app-tspu-test - 3.1`, test.htm 199491 байт, md5 `25b3fb2d31ee43e4260dc05d837937a4`).
- **НЕ БАГ.** Сравнение `grep -c` (строки) с `py s.count()` (вхождения) даёт разные числа по определению.

### 28.5. Проверка стратегий на реальном отчёте (2026-12-20)
- Класс ТСПУ: **L0-** (TLS 1.2 и 1.3 совпадают).
- Минимальная `multidisorder:pos=midsld` — **AVAILABLE** на TLS 1.2 и 1.3.
- **`fool=badsum` выбран правильно**: голый `badsum:repeats=6` — UNAVAILABLE (28), но `badsum + multidisorder:pos=midsld` / `+ multisplit:pos=1,...` — AVAILABLE. `badsumOk = true`.
- `tcpMd5Ok = true`, `cloneOk = true` — также корректно (по логу).
- fake-IP DNS (198.18.x.x) — норма; blockcheck переключился на DoH (`cloudflare-dns.com` — OK).
- Универсальные 8–11 — страховка; для L0- основной выбор — 1 (минимальная) или 4 (лестница).

## 29. build.py: обновление устаревших маркеров test.htm (выполнено 2026-12-20)

- В кортеже «очистка домена/ошибки запуска»: `"Класс-тест ТСПУ провайдера"` → `"Экспресс-диагностика фильтрации ТСПУ вашего провайдера"`.
- В кортеже «кнопки/версия»: `"(версия: v"` → `"tspu-subtitle"` (CSS-класс заголовка).
- Проверка: счётчики `Класс-тест: 0, версия: v: 0, Экспресс: 1, tspu-subtitle: 2`.
- **EXIT=2 для ipk** — ложные warnings о дисбалансе скобок JS (`test.htm: 502/503, 2058/2054`; `device.htm: 120/121, 503/502`). Реальная проверка — JScript (`JSCRIPT OK`). Файлы создаются, размеры совпадают. **Не баг.**
- Остальные маркеры — проверены, OK: gone-список (cbi-progressbar, tspu_pct, tspu_progress, «Статус: ») отсутствует by design; «Останавливаю Zapret2 на время теста» — найден в CLI (проверка `not in htm_t and not in t` — OR-семантика).

## 30. apk-tools в WSL: non-interactive PATH (2026-12-20)

- `wsl bash -c '...'` — non-interactive shell, `.bashrc` не читается → `~/bin/apk` не в PATH → `build.py` выдаёт «apk не собран».
- Решение: `wsl bash -c 'sudo cp ~/apk-tools/sbin/apk.static /usr/local/bin/apk && sudo chmod +x /usr/local/bin/apk'` (если `~/apk-tools/sbin/apk.static` есть) — либо перекачать `apk-tools-static-3.0.12-r0.apk` из Alpine edge, распаковать, скопировать.
- Проверка: `wsl bash -c 'which apk && apk --version'` → `/usr/local/bin/apk`, `apk-tools 3.0.12`.
- Альтернатива: `wsl bash -c 'export PATH=$HOME/bin:$PATH; ... build.py ...'`.
- `build_apk.sh` (`dist/build_apk.sh` или корневой) — отдельный скрипт для .apk; требует синхронизации `apk-data ← src` + `apk-tools 3.x` + `unshare -r`.
- Сборка .apk: `wsl bash -c 'cd /mnt/d/DOCS/TSPU-test && ARCH=<arch> bash build_apk.sh apk-data dist'`.

## 31. 8 пакетов 3.1 (пересобраны 2026-12-21 после §35)

### 31.1. Состав `dist/` (актуальный релиз на 21.12.2026)

| Файл | Размер | Назначение |
|---|---:|---|
| `luci-app-tspu-test_3.1_aarch64_cortex-a53.ipk` | ~2.5 МБ | полный (с бинарниками), OpenWrt 24.x aarch64 |
| `luci-app-tspu-test_3.1_aarch64_cortex-a53.apk` | ~2.5 МБ | полный (с бинарниками), OpenWrt 25.x aarch64 |
| `luci-app-tspu-test_3.1_mipsel_24kc.ipk` | ~178 КБ | CLI-only (без ELF), 24.x ramips/mt7621 |
| `luci-app-tspu-test_3.1_arm_cortex-a7_neon-vfpv4.ipk` | ~178 КБ | CLI-only, 24.x ipq40xx |
| `luci-app-tspu-test_3.1_arm_cortex-a15_neon-vfpv4.ipk` | ~178 КБ | CLI-only, 24.x ipq806x |
| `luci-app-tspu-test_3.1_mipsel_24kc-cli.apk` | ~176 КБ | CLI-only, 25.x |
| `luci-app-tspu-test_3.1_arm_cortex-a7_neon-vfpv4-cli.apk` | ~176 КБ | CLI-only, 25.x |
| `luci-app-tspu-test_3.1_arm_cortex-a15_neon-vfpv4-cli.apk` | ~176 КБ | CLI-only, 25.x |

Плюс `dist/build_apk.sh`, `dist/install.sh`, `dist/uninstall.sh` (копируются `build.py`).

### 31.2. apk-tools в WSL
`/usr/local/bin/apk` — 3.0.12-r0, x86_64 (Alpine edge). Проверка: `wsl bash -c 'which apk && apk --version'`.

### 31.3. Бинарники и CLI-only
- `src/usr/bin/{utlscurl,ytsniff}` — только aarch64 (1.8 МБ + 549 КБ, UPX). Go-исходников нет.
- Бэкап бинарников — `~/tspu_bins/` (home, ext4). **Не `/tmp`** — tmpfs (§21.27).
- CLI-only: удалить оба файла из `src/usr/bin/` → собрать → восстановить из `~/tspu_bins/`.
- aarch64 полный — с бинарниками.

### 31.4. Что работает в CLI-only
- Работает: **Тест** (shell + curl), **Транспорт** (SNI-проба, ремап), **Генератор**, **Канарейка**, **Прод-проба**, **Валидатор без uTLS** (fallback на curl).
- Не работает: **Подбор** (`ttcore.sh` → «Нет /usr/bin/ytsniff», `ttcore.sh:58`), **Валидатор с uTLS** (fallback «utlscurl не найден — обычный curl»).
- `ttcore.sh:138–139`, `ttcore.sh:424–438` — graceful-обработка отсутствия бинарников.

### 31.5. Установка
OpenWrt 24.x (opkg):

    opkg --force-reinstall install /tmp/luci-app-tspu-test_3.1_<arch>.ipk

OpenWrt 25.x (apk):

    apk add --allow-untrusted --force-non-repository /tmp/luci-app-tspu-test_3.1_<arch>-cli.apk

После установки: `/etc/init.d/rpcd restart; rm -rf /tmp/luci-*`.

### 31.6. Тестирование
Владелец тестирует только aarch64 (`RouteRich 24.10.8`, `aarch64_cortex-a53`). Остальные 6 пакетов (3 ipk + 3 apk CLI-only) — на сообщество.

### 31.7. Проверка arch/apk/ipk (без двойных кавычек)

    wsl bash -c 'cd /mnt/d/DOCS/TSPU-test && for A in mipsel_24kc arm_cortex-a7_neon-vfpv4 arm_cortex-a15_neon-vfpv4; do echo ===$A===; apk adbdump dist/luci-app-tspu-test_3.1_${A}-cli.apk > /tmp/ab_$A.txt; grep -c -e utlscurl -e ytsniff /tmp/ab_$A.txt; grep -m1 -e arch: /tmp/ab_$A.txt; done'

### 31.8. Пересборка 21.12.2026 (§35 + §37)
- `build8.sh` запущен повторно после §35 (вставка 4 блоков в `tspuGenerate`).
- ipk: EXIT=2 (ложные warnings о скобках; JScript OK; файлы созданы).
- apk: EXIT=0.
- SHA256SUMS.txt пересобран (8 строк, LF, ASCII); новые хеши — см. §37.

## 32. PowerShell/WSL — грабли (2026-12-20)

- **here-string `$s = @'...'@`** в PS: закрывающая `'@` — в колонке 0, на своей строке. Не использовать для генерации .sh.
- **heredoc `<<`** в PS — `MissingFileSpecification`.
- **`for ...; do ...; done` в `wsl bash -c '...'`** — ломается. 3 отдельных вызова вместо цикла.
- **`sudo wsl ...`** — нельзя. Правильно: `wsl bash -c 'sudo ...'`.
- **`$PATH`/`$?` в `wsl bash -c '... echo PATH=$PATH'`** — PowerShell раскрывает `$PATH` до передачи. Использовать `wsl bash -c 'echo "$PATH"'` или `env`.
- **Двойные `"` внутри `wsl bash -c '...'`** — WSL переупаковывает. Правило: никаких `"` внутри `wsl bash -c '...'`.
- **`|` внутри `wsl bash -c '...'`** — работает.
- **`/tmp` в WSL — tmpfs**. Бэкапы — в `~/tspu_bins/` или `/mnt/d/`.
- **`dist/` файлы `build_apk.sh`/`install.sh`/`uninstall.sh`** — копии из корня.
- **`Move-Item` в PS с трейлинг-слэшем** — работает.
- **Копипаст из консоли с `PS C:\...>`**: иногда команды склеиваются. Отправлять по одной строке.

## 33. Уборка каталога `D:\DOCS\TSPU-test\` (2026-12-20)

Цель: убрать устаревшие 3.2.x артефакты, старые архивы, справочники-прототипы. Оставить актуальный 3.1.
Перенос — в `D:\DOCS\TSPU-test-archive-2026-12-20\`.

### 33.1. Уже перенесено пользователем (7 позиций)
`CHANGELOG-3.2.1-to-3.2.2.md`, `Аудит-TSPU-test-3.2.2.md`, `tspu-test-3.2.2-audit-fixes.patch`, `TSPU-test-src-3.1.zip`, `TSPU-test-src-3.1-review.zip`, `отчеты.zip`, `tmp/`.

### 33.2. Переносит Bionic (7 позиций + пересборка SHA256SUMS)
- `Найденные баги.txt`, `REVIEW-NOTES.md`, `bug.md`, `GGC-Variant-A-Design.md`, `ggc-variant-a/`, `tspu-class-test/`, `yt-dpi/`
- `SHA256SUMS.txt` → в архив; затем пересобрать в корне.

### 33.3. Остаётся в корне после уборки
Папки: `.github/`, `apk-data/`, `build/`, `dist/`, `docs/`, `Manual Zapret/`, `scripts/`, `src/`.
Файлы: `AGENTS.md`, `build.py`, `build_apk.sh`, `CHANGELOG-3.0-to-3.1.md`, `install.sh`, `README.md`, `uninstall.sh`, `АУДИТ-v3.1-повторный.md`, `ОТЧЁТ-v3.1-релиз.md`, `ОТЧЁТ-v3.1.md`, `SHA256SUMS.txt`.

### 33.4. Формат SHA256SUMS.txt
`<sha256-lowercase>  <basename>` (два пробела), ASCII, LF. Файлы — все `dist/luci-app-tspu-test_3.1_*.ipk` и `dist/luci-app-tspu-test_3.1_*.apk` (8 штук).

## 34. Генерация 8 пакетов 3.1 — build8.sh (2026-12-20)

- Готовый скрипт: `D:\DOCS\TSPU-test\build8.sh` (LF, не CRLF).
- Запуск: `wsl bash /mnt/d/DOCS/TSPU-test/build8.sh`.
- Порядок (см. §31): бэкап бинарников в `~/tspu_bins/` → aarch64 полный ipk → aarch64 полный apk → удалить бинарники из src → 3 ipk CLI-only → apk-data ← src (CLI-only) → 3 apk CLI-only → восстановить бинарники.
- **Имена**: ipk — без `-cli` (даже CLI-only), apk CLI-only — с `-cli.apk`, aarch64 apk — без суффикса.
- Идемпотентно: повторный запуск перезаписывает dist/.

## 35. Zapret2 v1.0.9 — новые возможности (выполнено 2026-12-21)

Что вошло в Zapret2 v1.0.9 (по changelog):

- **nfqws2 `--interpreter`** — режим Lua-интерпретатора без перехвата пакетов.
- **`-#` prefix** — подстановка отрицательной длины переменной (в zapret-lib).
- **`winws2` `applist`** — фильтр по процессам. **Только Windows** (`winws2`). В Linux-версии `nfqws2` (OpenWrt) отсутствует.
- **`wssize_fixer`** (zapret-antidpi) — вариант `wssize` с лечением скорости скачивания. После `cutoff` не отключается, а увеличивает `wsize` в `2**(orig_scale-scale)` раз до конца соединения. Требует `NFQWS2_PORTS_TCP_KEEPALIVE` (Linux) / `--wf-tcp-empty` (Windows). Режет CPU.
- **`standard_success_detector`** — http-ответы не-редирект и не-DPI редирект считаются удачей.
- **builder_linux** — параллельная сборка deps, `DYNAMIC=1`, `LUAEXPORT=1`, примеры сборки lua-модулей.
- **AI фиксы** — множество мелких исправлений.

### 35.1. Что внедрено в TSPU test (21.12.2026)

| Функция | Применимость | Что сделано |
|---|---|---|
| `wssize_fixer` | ✅ Да (Linux `nfqws2`) | Добавлен «ВАРИАНТ 12 — wssize_fixer» в `o.push` при `freeze`/16 КБ. Только текст, в `tspuApplyList` не включён. |
| `applist` | ❌ Нет (только Windows) | Не внедрять в LuCI-пакет OpenWrt. |
| `--out-range` / `--in-range` | ✅ Уже используются | Добавлен «ВАРИАНТ 13 — QUIC-блок» при `quic`/`QUIC`/`udp 443`. |
| Per-device (TLS-стек) | ✅ Частично | Блок «PER-DEVICE (TLS-стек)» при `device=`/`устройство` в отчёте. |
| QUIC | ✅ Да | См. выше — «ВАРИАНТ 13 — QUIC-блок». |
| Адаптивность | ✅ Частично | Блок «ПРОВЕРКА АДАПТИВНОСТИ» при `адаптив`/`circular`/`флап`/`Ротор`. |

### 35.2. Где в коде
В `tspuGenerate` — между `o.push('    (проверка: nfqws2 --help; неизвестная механика отбросит всю строку — тогда 8–10)');` и `/* Применение в Zapret2: сохранить варианты для кнопок */`. Вставлены: `_hFz`, `_hQuic`, `_hAdapt`, `_hDev` + 4 if-блока. `pushVar` не тронут.

### 35.3. Проверка (21.12.2026)
- `_hFz: 2, _hQuic: 2, _hAdapt: 2, _hDev: 2` — по 1 объявлению + 1 использованию в `if`.
- `wssize_fixer: 3` (все 3 — внутри нового блока: заголовок, «попробуйте wssize_fixer», `--lua-desync=wssize_fixer:...`). Ожидание «1» в промте было неточным — не баг.
- `JSCRIPT OK (1 blocks)`.
- `pushVar` не тронут: wssize_fixer/QUIC/адаптивность/per-device — только текстовые блоки в выводе, без кнопок.
- В UI: «ПРОВЕРКА АДАПТИВНОСТИ» и «PER-DEVICE» должны появиться на отчёте L0- (есть `circular` и `устройство`). «ВАРИАНТ 12/13» — только при `freeze`/`quic` в отчёте.

## 36. Ограничения локальной модели QWEN4 35B A3B (2026-12-20)

Hardware: AMD Ryzen 9 5900HX, Vega8, 32GB RAM. CPU-only (без GPU), MoE 3B активных, ~5–10 tok/s.

**Следствие: всегда дробить задачи на мелкие** — 1 промт = 1 файл/шаг, ≤5 tool calls, ≤60 строк промта.

Правила (дополняют §23):

1. **Не давать многозадачных промтов**. Только одна задача за промт.
2. **Reasoning Budget = 0** — для рутины. Включать (~2048–4096) только для планирования.
3. **Контекст = 32k** (подтверждено скриншотом LM Studio — 32768). При ошибке «context length too small» — проверить Context Length в LM Studio.
4. **Auto-reviewer** — отключить или 3 коротких правила.
5. **Механика — PowerShell/WSL, не Bionic**.
6. **Не прикладывать скриншоты** — если не критично.
7. **После 3+ ошибок подряд** — новая сессия.
8. **Проверка — готовыми скриптами** (§18, §21).
9. **Никогда не давать** «замени блок X на Y» — только однострочные замены + полная замена функции.
10. **Промт — в чистом виде**: без `---`, без `**Где**:`, начинается с «Прочитай @AGENTS.md.».

## 37. Релиз 3.1 — пересборка после §35 (2026-12-21)

- §35 (4 блока: wssize_fixer, QUIC, адаптивность, per-device) применён в `src/usr/lib/lua/luci/view/tspu-test/test.htm`; JScript OK; счётчики совпали.
- 8 пакетов пересобраны (`build8.sh`, §34): ipk EXIT=2 (ложные warnings), apk EXIT=0; файлы созданы (2.5M / 176–178K).
- SHA256SUMS.txt пересобран (8 строк, LF, ASCII):
  - `b8e872d2e685a14a83693f379c7524cc604fb904082e6faab55a6add4cf95f18  luci-app-tspu-test_3.1_aarch64_cortex-a53.apk`
  - `e2ce4221634ed4603b2857a04ad52528fdb64161565f8e1d1251325b6896c24e  luci-app-tspu-test_3.1_aarch64_cortex-a53.ipk`
  - `922da1e614a81db9b78764312b463f545fecfeb0b5efac595fa5b81152925313  luci-app-tspu-test_3.1_arm_cortex-a15_neon-vfpv4-cli.apk`
  - `17ac26a4aa2f4275919c6a1c5ba84372a03c503b78b1688398b93e02fd804dbe  luci-app-tspu-test_3.1_arm_cortex-a15_neon-vfpv4.ipk`
  - `e762a217475686a6c8269dff3f6d14ce37da0f9292c40f44b04273a8864792d6  luci-app-tspu-test_3.1_arm_cortex-a7_neon-vfpv4-cli.apk`
  - `dde4c1757959ee1731427f894164cbd66ca8f1281bc20453d8b1bb0332b1d890  luci-app-tspu-test_3.1_arm_cortex-a7_neon-vfpv4.ipk`
  - `6d5a516274760c1848a560d61a444e7952b3b6bf0c866ad0a62574b081d41941  luci-app-tspu-test_3.1_mipsel_24kc-cli.apk`
  - `ce9ee73a26d65bff7ce642b84930b0eed3873a1ca94e366b9f98db4adb2bc6c3  luci-app-tspu-test_3.1_mipsel_24kc.ipk`
- CHANGELOG-3.0-to-3.1.md — дополнен §19 «Правки 21.12.2026» (Zapret2 v1.0.9).
- GitHub Release v3.1 — пользователь перезаливает файлы вручную (8 пакетов + CHANGELOG + SHA256SUMS).