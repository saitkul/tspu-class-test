@echo off
rem ============================================================
rem  TSPU test - standalone client for Windows
rem  Double-click me. Results go to .\zapret_class_test_results
rem  and the report is copied to the clipboard.
rem  -SelfTest argument runs the offline logic check.
rem ============================================================
setlocal
set "ZT_BAT=%~f0"
if /i "%~1"=="-SelfTest" set "ZT_SELFTEST=1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$utf8=New-Object System.Text.UTF8Encoding($false); $t=[IO.File]::ReadAllText($env:ZT_BAT,$utf8); $code=[regex]::Match($t,'(?sm)^#__PS_PAYLOAD__#\r?\n(.*?)\r?\n#__SH_PAYLOAD__#\r?\n').Groups[1].Value; if(-not $code){Write-Host 'Payload markers not found' -ForegroundColor Red; exit 1}; $sh=[regex]::Match($t,'(?sm)^#__SH_PAYLOAD__#\r?\n(.*)').Groups[1].Value; $dir=[IO.Path]::GetDirectoryName($env:ZT_BAT); & ([scriptblock]::Create($code)) -EmbeddedSh $sh -BaseDir $dir"
set "ZT_ERR=%errorlevel%"
if not "%ZT_ERR%"=="0" if not defined ZT_SELFTEST pause
exit /b %ZT_ERR%

#__PS_PAYLOAD__#
# =====================================================================
#  zapret_class_test.ps1 (v1.2.0)
#  Запуск class-теста Zapret2 (script.sh / версия 7) на роутере по SSH
#  и копирование отчёта в буфер обмена: от строки «=== ИТОГ ===»
#  до строки «=== конец отчёта ===» включительно.
#
#  Портативный: скрипт работает из любой папки, где лежит. Результаты
#  сохраняются в подпапку zapret_class_test_results РЯДОМ со скриптом.
#
#  Всё через exec-канал SSH (без интерактивного терминала):
#  загрузка — короткими пакетами (лимит Dropbear ~9000 байт на команду),
#  тест — фоном на роутере с опросом файла вывода (живой прогресс).
#
#  Запуск:
#    правый клик по файлу -> «Выполнить с помощью PowerShell», либо:
#    powershell -NoProfile -ExecutionPolicy Bypass -File zapret_class_test.ps1
#
#  Необязательные параметры (для повторных запусков без вопросов):
#    -RouterIP 192.168.1.1 -Port 22 -User root -Password 'пароль'
#    -ScriptPath 'путь\к\script.sh'
#    -Domain "www.youtube.com rr1---sn-x.googlevideo.com" -Repeats 3 -WaitSec 8
#      # несколько доменов через пробел: каждый - отдельный прогон с своей секцией отчёта
#    -NoPause    # не ждать Enter в конце (для автоматизации)
#    -SelfTest   # проверить логику без подключения к роутеру
# =====================================================================

param(
    [string]$RouterIP,
    [int]$Port = 22,
    [string]$User = "root",
    [string]$Password,
    [string]$ScriptPath,
    [string]$Domain,
    [int]$Repeats = 0,
    [double]$WaitSec = 0,
    [int]$MaxMinutes = 30,
    [string]$EmbeddedSh = "",
    [string]$BaseDir = "",
    [switch]$NoPause,
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

# Единый .bat передаёт режим самопроверки через переменную окружения
$SelfTest = [bool]$SelfTest -or ($env:ZT_SELFTEST -eq "1")

# ---------- Константы удалённой стороны ----------
$RemoteScriptPath = "/tmp/zapret_class_test.sh"
$RemoteB64Path    = "/tmp/zapret_class_test.b64"
$RemoteOutPath    = "/tmp/zapret_class_test.out"
$UploadOkMark     = "ZT_UPLOAD_OK"
$ReUploadOk       = "^\s*$UploadOkMark\s*$"
$ReNotFound       = '(?i)not found|No such file'
$ReItog           = '^=== ИТОГ'
$ReEnd            = '^=== конец отчёта ===\s*$'

# =====================================================================
#  Функции
# =====================================================================

function Get-LocalScriptBytes {
    # Находит script.sh и возвращает его байты (UTF-8); при заданных
    # -Domain/-Repeats/-WaitSec переписывает строку запуска теста.
    # Порядок: явный параметр -> встроенная копия (из единого .bat) ->
    # рядом со скриптом -> в текущей папке. Никаких жёстких путей.
    # -DomainOverride: домен для текущей итерации мульти-доменного прогона.
    param(
        [string]$DomainOverride = "",
        [string]$RepeatsOverride = "",
        [string]$WaitOverride = ""
    )
    $candidates = @()
    if ($ScriptPath) { $candidates += $ScriptPath }
    if ($EmbeddedSh) {
        # script.sh встроен в единый .bat. .bat хранится в CRLF — для ash
        # обязателен LF (иначе ломаются heredoc-теги «EOF\r»).
        $shNorm = $EmbeddedSh -replace "`r`n", "`n"
        $shNorm = $shNorm -replace "`r", "`n"
        $tmpDir = Join-Path ([IO.Path]::GetTempPath()) ("zapret_class_test_" + [IO.Path]::GetRandomFileName())
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        $emb = Join-Path $tmpDir "script.sh"
        [IO.File]::WriteAllText($emb, $shNorm, (New-Object System.Text.UTF8Encoding($false)))
        $candidates += $emb
        $script:ExtractedScriptPath = $emb
    }
    if ($PSScriptRoot) { $candidates += (Join-Path $PSScriptRoot "script.sh") }
    $candidates += (Join-Path (Get-Location).Path "script.sh")

    $localScript = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $localScript) {
        throw "Не найден script.sh. Положите его рядом с zapret_class_test.ps1 или укажите путь: -ScriptPath 'путь\к\script.sh'"
    }

    $text = [System.IO.File]::ReadAllText($localScript)

    # Внешний script.sh может быть из клона под Windows (CRLF): на роутере
    # ash ломается на «EOF\r» в heredoc-тегах. Нормализуем в LF для любого
    # источника (встроенная копия нормализуется тем же способом).
    $text = $text -replace "`r`n", "`n"
    $text = $text -replace "`r", "`n"

    $effDomain = if ($DomainOverride) { $DomainOverride } elseif ($Domain) { $Domain } else { "" }
    $effRep    = if ($RepeatsOverride) { $RepeatsOverride } elseif ($Repeats -gt 0) { "$Repeats" } else { "" }
    $effWait   = if ($WaitOverride)   { $WaitOverride }   elseif ($WaitSec -gt 0) { "$WaitSec" } else { "" }

    if ($effDomain -or $effRep -or $effWait) {
        $dom  = if ($effDomain) { $effDomain } else { "www.youtube.com" }
        $rep  = if ($effRep)    { $effRep }    else { "3" }
        $tail = ""
        if ($effWait)           { $tail = " $effWait" }
        $newLine = "sh /tmp/class_runner.sh /tmp/list_stage1.txt $dom $rep$tail"
        $text = [regex]::Replace($text, '(?m)^sh /tmp/class_runner\.sh .*$', $newLine)
        Write-Host "Строка запуска теста переопределена: $newLine"
    }

    $size = [Text.Encoding]::UTF8.GetByteCount($text)
    Write-Host ("Локальный скрипт: {0} ({1} байт)" -f $localScript, $size)
    return ,([Text.Encoding]::UTF8.GetBytes($text))
}

function Split-Base64Lines {
    param([byte[]]$Bytes, [int]$Width = 76)
    $b64 = [Convert]::ToBase64String($Bytes)
    $lines = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $b64.Length; $i += $Width) {
        $len = [Math]::Min($Width, $b64.Length - $i)
        $lines.Add($b64.Substring($i, $len))
    }
    return ,$lines
}

function New-UploadB64Commands {
    # Загрузка через base64: каждый exec-запрос к Dropbear должен быть
    # короче ~9000 байт, поэтому b64 дописывается в файл пакетами.
    # Требует на роутере апплет base64 (есть не на всех прошивках!).
    param([byte[]]$Bytes)
    $b64Lines = Split-Base64Lines -Bytes $Bytes
    $cmds = New-Object System.Collections.Generic.List[string]
    $cmds.Add(": > $RemoteB64Path")
    $batch = New-Object System.Text.StringBuilder
    $batchLen = 0
    foreach ($l in $b64Lines) {
        $piece = "echo '$l' >> $RemoteB64Path; "
        if ($batchLen + $piece.Length -gt 6500) {
            $cmds.Add($batch.ToString().TrimEnd())
            [void]$batch.Clear(); $batchLen = 0
        }
        [void]$batch.Append($piece); $batchLen += $piece.Length
    }
    if ($batchLen -gt 0) { $cmds.Add($batch.ToString().TrimEnd()) }
    $cmds.Add(('base64 -d ' + $RemoteB64Path + ' > ' + $RemoteScriptPath + ' && rm -f ' + $RemoteB64Path + ' && echo ' + $UploadOkMark + '; echo "__ZT_SIZE_$(wc -c < ' + $RemoteScriptPath + ')__"'))
    return New-Object psobject -Property @{ Mode = "base64"; Commands = $cmds; ExpectedSize = $Bytes.Length }
}

function New-UploadTextCommands {
    # Загрузка текстом через quoted-heredoc: на роутере нужен только cat
    # (base64 есть не на всех прошивках). CR/табы нормализуются, строки
    # режутся в пакеты по ~6,3 КБ (лимит Dropbear ~9000 байт).
    # Возвращает объект с командами и размером после нормализации.
    param([byte[]]$Bytes)
    $text = [Text.Encoding]::UTF8.GetString($Bytes)
    $text = $text -replace "`r`n", "`n"
    $text = $text -replace "`r", "`n"
    $text = $text.TrimEnd("`n") + "`n"
    $normBytes = [Text.Encoding]::UTF8.GetBytes($text)
    $tag = "ZTTEXT1"
    $lines = $text -split "`n"
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq "") { $lines = $lines[0..($lines.Count - 2)] }

    $cmds = New-Object System.Collections.Generic.List[string]
    $packet = New-Object System.Collections.Generic.List[string]
    $packetBytes = 0
    $first = $true
    foreach ($l in $lines) {
        if ($l -eq $tag) { throw "Строка скрипта совпадает с тегом heredoc — это баг генератора" }
        $lBytes = [Text.Encoding]::UTF8.GetByteCount($l) + 1
        $headBytes = [Text.Encoding]::UTF8.GetByteCount("cat > $RemoteScriptPath <<'$tag'") + $tag.Length + 2
        if ($packetBytes -eq 0) { $packetBytes = $headBytes }
        if ($packetBytes + $lBytes -gt 6300) {
            # закрыть текущий пакет
            $head = if ($first) { "cat > $RemoteScriptPath <<'$tag'" } else { "cat >> $RemoteScriptPath <<'$tag'" }
            $body = $head + "`n" + (($packet -join "`n")) + "`n" + $tag
            $cmds.Add($body)
            $first = $false
            $packet = New-Object System.Collections.Generic.List[string]
            $packetBytes = $headBytes
        }
        $packet.Add($l)
        $packetBytes += $lBytes
    }
    if ($packet.Count -gt 0) {
        $head = if ($first) { "cat > $RemoteScriptPath <<'$tag'" } else { "cat >> $RemoteScriptPath <<'$tag'" }
        $body = $head + "`n" + (($packet -join "`n")) + "`n" + $tag
        $cmds.Add($body)
    }
    $cmds.Add(('echo ' + $UploadOkMark + '; echo "__ZT_SIZE_$(wc -c < ' + $RemoteScriptPath + ')__"'))
    return New-Object psobject -Property @{ Mode = "text"; Commands = $cmds; ExpectedSize = $normBytes.Length }
}

function Test-RemoteBase64 {
    # Есть ли на роутере апплет base64 (на RouterRich его может не быть).
    param($Session)
    $r = Invoke-RemoteExec -Session $Session -Command "command -v base64 >/dev/null 2>&1 && echo ZT_B64_YES || echo ZT_B64_NO" -TimeOutSec 20
    $s = (@($r.Output) -join " ")
    return ($s -match 'ZT_B64_YES')
}

function Test-RemotePidAlive {
    # Жив ли процесс на роутере. Важно: $! возвращает PID даже упавшего
    # фонового задания (например, когда нет nohup), поэтому после запуска
    # нужна проверка живости.
    param($Session, [string]$PidToCheck)
    $r = Invoke-RemoteExec -Session $Session -Command ("kill -0 $PidToCheck 2>/dev/null; echo __ZT_ALIVE_" + '$?__') -TimeOutSec 20
    $s = (@($r.Output) -join " ")
    if ($s -match '__ZT_ALIVE_(\d+)__') { return ($Matches[1] -eq '0') }
    return $false
}

function Fetch-RemoteFile {
    # Скачивает текстовый файл с роутера (exec + cat). Полный лог blockcheck
    # может быть крупным (десятки-сотни КБ) — exec-канал это выдерживает.
    # Если файла нет (тест упал до его создания) — вернёт пустой массив.
    param($Session, [string]$Path, [int]$TimeOutSec = 180)
    try {
        $r = Invoke-RemoteExec -Session $Session -Command ("cat " + $Path + " 2>/dev/null") -TimeOutSec $TimeOutSec
        if ($r -and $r.Output) { return @($r.Output) }
    } catch { }
    return @()
}

function New-LaunchCommand {
    # Запуск теста в фоне: вывод — в файл на роутере, опрашиваем его потом.
    # $$/$?/$! внутри одиночных PS-кавычек не трогает PowerShell.
    # -NoNohup: запасной вариант, если на прошивке нет nohup.
    param([switch]$NoNohup)
    $nohup = ''
    if (-not $NoNohup) { $nohup = 'nohup ' }
    return (': > ' + $RemoteOutPath + '; ' + $nohup + 'sh -c ''sh ' + $RemoteScriptPath + '; echo __ZT_RC_$?__'' > ' + $RemoteOutPath + ' 2>&1 & echo __ZT_PID_$!__')
}

function Read-ReportBlock {
    # Извлекает блок от «=== ИТОГ» до «=== конец отчёта ===» включительно.
    param([string[]]$Lines)
    $startIdx = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match $ReItog) { $startIdx = $i; break }
    }
    if ($startIdx -lt 0) { return $null }
    # Буфер при мульти-домене должен содержать отчёты ВСЕХ доменов:
    # берём от первого «=== ИТОГ» до ПОСЛЕДНЕГО «=== конец отчёта ===»
    $endIdx = -1
    for ($i = $startIdx; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match $ReEnd) { $endIdx = $i }
    }
    if ($endIdx -lt 0) { $endIdx = $Lines.Count - 1 }   # конец отчёта не найден — берём до конца
    return ,($Lines[$startIdx..$endIdx])
}

function Confirm-Upload {
    # Проверка результата загрузки: маркер OK + совпадение размера.
    # Возвращает размер или $null.
    param([string[]]$OutLines, [int]$ExpectedSize)
    if (-not ($OutLines | Where-Object { $_ -match $ReUploadOk })) { return $null }
    $size = -1
    foreach ($l in $OutLines) { if ($l -match '__ZT_SIZE_(\d+)__') { $size = [int]$Matches[1] } }
    if ($size -ne $ExpectedSize) { return $null }
    return $size
}

# ---------- Транспорт: Posh-SSH ----------

function Assert-PoshSSH {
    if (Get-Module -ListAvailable -Name Posh-SSH) {
        Import-Module Posh-SSH -ErrorAction Stop
        Repair-PoshSSHAssembly
        return $true
    }
    Write-Host ""
    Write-Host "Модуль Posh-SSH не установлен. Он нужен для подключения по SSH с паролем." -ForegroundColor Yellow
    $answer = Read-Host "Установить Posh-SSH сейчас (в профиль текущего пользователя)? [y/N]"
    if ($answer -match '^(y|yes|д|да)$') {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            try { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop | Out-Null } catch { }
            Install-Module -Name Posh-SSH -Scope CurrentUser -Force -ErrorAction Stop
            Import-Module Posh-SSH -ErrorAction Stop
            Repair-PoshSSHAssembly
            Write-Host "Posh-SSH установлен." -ForegroundColor Green
            return $true
        }
        catch {
            Write-Warning "Не удалось установить Posh-SSH: $($_.Exception.Message)"
        }
    }
    return $false
}

function Repair-PoshSSHAssembly {
    # Страховка для Windows PowerShell 5.1: заранее загрузить зависимости
    # Posh-SSH из папки модуля (например, System.Numerics.Vectors).
    try {
        $mod = Get-Module Posh-SSH
        if (-not $mod) { return }
        $dll = Get-ChildItem -Path $mod.ModuleBase -Recurse -Filter "System.Numerics.Vectors.dll" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($dll) { Add-Type -Path $dll.FullName -ErrorAction SilentlyContinue | Out-Null }
    }
    catch { }
}

function Test-RouterPort {
    # Быстрая TCP-проверка порта SSH, чтобы не ждать 10 c до ошибки.
    param([string]$HostName, [int]$PortNumber, [int]$TimeoutMs = 3000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $PortNumber, $null, $null)
        if ($async.AsyncWaitHandle.WaitOne($TimeoutMs) -and $client.Connected) { return $true }
        return $false
    }
    catch { return $false }
    finally { $client.Close() }
}

function Connect-RouterSSH {
    param([pscredential]$Credential)
    try {
        return New-SSHSession -ComputerName $RouterIP -Port $Port -Credential $Credential -AcceptKey -ErrorAction Stop
    }
    catch {
        # Старые версии Posh-SSH не знают параметр -AcceptKey
        return New-SSHSession -ComputerName $RouterIP -Port $Port -Credential $Credential -ErrorAction Stop
    }
}

function Invoke-RemoteExec {
    # Короткая команда через exec-канал. Возвращает исходный объект
    # результата (свойства .Output и .Error).
    param($Session, [string]$Command, [int]$TimeOutSec = 120)
    try {
        $r = Invoke-SSHCommand -SSHSession $Session -Command $Command -TimeOut $TimeOutSec -ErrorAction Stop
    }
    catch {
        $r = Invoke-SSHCommand -SessionId $Session.SessionId -Command $Command -TimeOut $TimeOutSec -ErrorAction Stop
    }
    return $r
}

function Get-ConfirmedLines {
    # Чистая логика «что можно печатать»: пока тест жив, последняя строка
    # файла может быть недописанной (cat отдаёт её как строку без \n),
    # поэтому удерживаем её до следующего опроса. Когда тест завершён —
    # печатаем всё. Возвращает @(строки_к_печати, новый_счётчик).
    param([int]$ShownCount, [string[]]$Lines, [bool]$Alive)
    $safeCount = $Lines.Count
    if ($Alive -and $safeCount -gt 0) { $safeCount-- }   # последняя строка ещё может расти
    if ($safeCount -lt $ShownCount) { $safeCount = $ShownCount }
    $toPrint = @()
    if ($safeCount -gt $ShownCount) { $toPrint = $Lines[$ShownCount..($safeCount - 1)] }
    return @($toPrint, $safeCount)
}

function Invoke-PollRun {
    # Опрашивает файл вывода фонового теста и печатает новые строки.
    # Завершение: процесс умер (kill -0) ИЛИ в выводе замечен последний
    # маркер script.sh («Полный лог:») — срабатывает то, что наступит раньше.
    param($Session, [string]$RemotePid, [int]$MaxRunMinutes = 30)
    $content   = New-Object System.Collections.Generic.List[string]
    $shownCnt  = 0
    $start     = Get-Date
    $deadline  = $start.AddMinutes($MaxRunMinutes)
    $lastBeat  = $start
    $doneMark  = '^Полный лог:'

    while ($true) {
        $r = Invoke-RemoteExec -Session $Session -Command (
            "kill -0 $RemotePid 2>/dev/null; echo __ZT_ALIVE_" + '$?__' + "; cat $RemoteOutPath 2>/dev/null"
        ) -TimeOutSec 60

        $alive = $true
        $lines = @()
        if ($r -and $r.Output) {
            $out = @($r.Output)
            if ($out.Count -gt 0 -and $out[0] -match '^__ZT_ALIVE_(\d+)__') {
                $alive = ($Matches[1] -eq '0')
                $lines = if ($out.Count -gt 1) { $out[1..($out.Count - 1)] } else { @() }
            }
            else { $lines = $out }   # неожиданный формат — выведем как есть
        }
        foreach ($e in @($r.Error)) { if ("$e" -ne "") { Write-Verbose "router stderr: $e" } }

                $res = Get-ConfirmedLines -ShownCount $shownCnt -Lines $lines -Alive $alive
                foreach ($l in $res[0]) {
                    $t = "$l".TrimEnd("`r")
                    # Прогресс-строки blockcheck2 («Подготовка к тесту, прошло…»,
                    # «Проверка стратегий: N из M…») — шум: не печатаем и не сохраняем.
                    if ($t -match 'Не закрывайте терминал') { continue }
                    Write-Host $t
                    [void]$content.Add($t)
                }
                $shownCnt = $res[1]

        if (-not $alive) { break }   # всё уже напечатано (Alive=false отдаёт строки целиком)

        # Страховка от «вечно живого» PID: последний маркер script.sh уже в выводе
        $doneHit = $false
        foreach ($l in $content) { if ($l -match $doneMark) { $doneHit = $true; break } }
        if ($doneHit) { break }

        $now = Get-Date
        if ($now -gt $deadline) { throw "Превышено время ожидания ($MaxRunMinutes мин). Тест на роутере, возможно, ещё идёт (PID $RemotePid)." }
        if (($now - $lastBeat).TotalSeconds -ge 30) {
            # Прогресс script.sh напечатан \r-лентой и в основной поток не попадает
            # (последняя строка удерживается) — берём его отдельным запросом.
            $prog = ""
            try {
                $pr = Invoke-RemoteExec -Session $Session -Command ("tail -c 300 " + $RemoteOutPath + " 2>/dev/null | tr '\r' '\n' | tail -1") -TimeOutSec 20
                $prog = (@($pr.Output) -join " ").Trim()
            }
            catch { }
            if ($prog) {
                Write-Host ("  ...{0}" -f $prog) -ForegroundColor DarkGray
            }
            else {
                Write-Host ("  ...тест идёт: {0} c. Ждите завершения." -f [int]($now - $start).TotalSeconds) -ForegroundColor DarkGray
            }
            $lastBeat = $now
        }
        Start-Sleep -Seconds 4
    }
    return ,$content.ToArray()
}

# ---------- Транспорт: plink.exe (запасной вариант) ----------

function Find-Plink {
    $cmd = Get-Command plink.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    # $PSScriptRoot пуст при запуске payload'а через [scriptblock]::Create —
    # тогда ориентируемся на папку .bat ($BaseDir)
    $near = $null
    if ($PSScriptRoot) { $near = Join-Path $PSScriptRoot "plink.exe" }
    elseif ($BaseDir)  { $near = Join-Path $BaseDir "plink.exe" }
    if ($near -and (Test-Path $near)) { return $near }
    return $null
}

function Invoke-PlinkRun {
    param([string]$PlinkPath, [string]$PlainPassword, [byte[]]$Bytes)
    # stderr от plink не должен превращаться в ошибку при $ErrorActionPreference = Stop
    $ErrorActionPreference = "Continue"
    Write-Warning "Запасной режим plink: пароль передаётся в аргументах командной строки и виден в списке процессов. Пароль со спецсимволами (процент, крышка, кавычка) может не пройти. Для регулярного использования поставьте Posh-SSH."

    # Первый запуск может спросить про ключ хоста — отвечаем y
    cmd /c "echo y | `"$PlinkPath`" -ssh -P $Port -pw $PlainPassword -l $User $RouterIP exit" 2>$null | Out-Null

    # Выбор метода загрузки (как в основном пути): base64 есть -> b64, иначе heredoc-текст
    $hasB64 = $false
    $chk = & $PlinkPath -ssh -P $Port -pw $PlainPassword -l $User -batch $RouterIP "command -v base64 >/dev/null 2>&1 && echo ZT_B64_YES || echo ZT_B64_NO" 2>&1
    if ((@($chk) -join " ") -match 'ZT_B64_YES') { $hasB64 = $true }

    $plans = @()
    if ($hasB64) { $plans += (New-UploadB64Commands -Bytes $Bytes); $plans += (New-UploadTextCommands -Bytes $Bytes) }
    else { $plans += (New-UploadTextCommands -Bytes $Bytes); $plans += (New-UploadB64Commands -Bytes $Bytes) }

    $ok = $false
    $expected = 0
    foreach ($plan in $plans) {
        Write-Host ("Загрузка скрипта ({0}, {1} пакетов)..." -f $plan.Mode, $plan.Commands.Count) -ForegroundColor DarkGray
        $out = New-Object System.Collections.Generic.List[string]
        foreach ($cmd in $plan.Commands) {
            $res = & $PlinkPath -ssh -P $Port -pw $PlainPassword -l $User -batch $RouterIP $cmd 2>&1
            foreach ($l in $res) { [void]$out.Add("$l") }
        }
        $confirmed = Confirm-Upload -OutLines @($out) -ExpectedSize $plan.ExpectedSize
        if ($null -ne $confirmed) { $ok = $true; $expected = $confirmed; break }
        Write-Host "Способ «$($plan.Mode)» не подтвердился, пробую другой..." -ForegroundColor DarkGray
    }
    if (-not $ok) {
        throw "Загрузка не подтвердена ни одним способом (нет $UploadOkMark)."
    }

    Write-Host "Тест выполняется на роутере. Это занимает несколько минут, вывод появится по завершении..." -ForegroundColor Cyan
    $res = & $PlinkPath -ssh -P $Port -pw $PlainPassword -l $User -batch $RouterIP ("sh " + $RemoteScriptPath) 2>&1
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $res) { [void]$out.Add("$l") }
    return ,$out.ToArray()
}

# ---------- Общий сценарий ----------

function Show-Result {
    param(
        [string[]]$AllLines,
        [string[]]$ReportLines,
        [string]$SaveDir,
        [string[]]$RouterShortLines = @(),
        [string[]]$RouterFullLines  = @()
    )
    if (-not (Test-Path $SaveDir)) { New-Item -ItemType Directory -Path $SaveDir -Force | Out-Null }
    $stamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"

    $fullFile       = Join-Path $SaveDir ("zapret_test_{0}_full.log"    -f $stamp)
    $reportFile     = Join-Path $SaveDir ("zapret_test_{0}_report.txt" -f $stamp)
    $routerShortF   = Join-Path $SaveDir ("zapret_test_{0}_blockcheck_short.log" -f $stamp)
    $routerFullF    = Join-Path $SaveDir ("zapret_test_{0}_blockcheck_full.log"  -f $stamp)

    $AllLines | Set-Content -Path $fullFile -Encoding UTF8
    if ($ReportLines) { $ReportLines | Set-Content -Path $reportFile -Encoding UTF8 }
    if ($RouterShortLines.Count -gt 0) { $RouterShortLines | Set-Content -Path $routerShortF -Encoding UTF8 }
    if ($RouterFullLines.Count  -gt 0) { $RouterFullLines  | Set-Content -Path $routerFullF  -Encoding UTF8 }

    $clipboardText = if ($ReportLines) { $ReportLines -join "`r`n" } else { $AllLines -join "`r`n" }
    try {
        Set-Clipboard -Value $clipboardText -ErrorAction Stop
    }
    catch {
        # Linux/macOS: буферу обмена нужны xclip/wl-clipboard (Linux) или pbcopy (macOS есть по умолчанию)
        Write-Warning "Не удалось скопировать в буфер обмена: $($_.Exception.Message). Текст отчёта — в файле report.txt ниже, скопируйте его вручную."
    }

    Write-Host ""
    if ($ReportLines) {
        Write-Host ("Скопировано в буфер обмена: строк {0} (от «=== ИТОГ» до «=== конец отчёта ===»)." -f $ReportLines.Count) -ForegroundColor Green
    }
    else {
        Write-Host "Блок «=== ИТОГ … === конец отчёта ===» в выводе не найден: в буфер скопирован весь вывод теста." -ForegroundColor Yellow
    }
    Write-Host ("Консольный вывод: {0}" -f $fullFile)
    if ($ReportLines) { Write-Host ("Отчёт (файл):     {0}" -f $reportFile) }
    if ($RouterShortLines.Count -gt 0) { Write-Host ("Краткий лог blockcheck (для чата): {0}" -f $routerShortF) -ForegroundColor Green }
    if ($RouterFullLines.Count  -gt 0) { Write-Host ("Полный лог blockcheck:            {0}" -f $routerFullF) }
}

function Invoke-SelfTest {
    Write-Host "Самопроверка без подключения к роутеру..."
    # 1) base64: куски собираются обратно в те же байты
    $sample = [Text.Encoding]::UTF8.GetBytes("Проверка: --lua-desync=multidisorder:pos=midsld `n=== ИТОГ (www.youtube.com) ===`n")
    $lines  = Split-Base64Lines -Bytes $sample
    $back   = [Convert]::FromBase64String(($lines -join ""))
    $same   = ($back.Length -eq $sample.Length)
    if ($same) { for ($i = 0; $i -lt $sample.Length; $i++) { if ($back[$i] -ne $sample[$i]) { $same = $false; break } } }
    if (-not $same) { throw "SelfTest: base64 round-trip не сошёлся" }
    Write-Host ("  base64: OK ({0} байт -> {1} строк по 76)" -f $sample.Length, $lines.Count)

    # 2) извлечение отчёта
    $out = @(
        "предыдущие строки",
        "=== ИТОГ (www.youtube.com, список: /tmp/list_stage1.txt, повторов: 3, ожидание: 2.5 с) ===",
        "tls12 стабильно: 1 5 6 7 | нестабильно: нет | медленно: нет",
        "tls13 стабильно: 1 5 6 7 | нестабильно: нет | медленно: нет",
        "=== ОТЧЁТ ДЛЯ issue #1 (скопируйте всё между этими строками) ===",
        "Роутер: RouteRich AX3000",
        "Результат: итог",
        "=== конец отчёта ===",
        "Краткий лог: /tmp/class_test.log.short"
    )
    $block = Read-ReportBlock -Lines $out
    if (-not $block -or $block[0] -notmatch $ReItog -or $block[-1] -notmatch $ReEnd) {
        throw "SelfTest: извлечение отчёта не сработало"
    }
    Write-Host ("  извлечение отчёта: OK ({0} строк)" -f $block.Count)

    # 3) подмена строки запуска
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("zapret_selftest_{0}.sh" -f (Get-Random))
    "sh /tmp/class_runner.sh /tmp/list_stage1.txt www.youtube.com 3" | Set-Content -Path $tmp -Encoding UTF8
    $savedScriptPath = $ScriptPath; $savedDomain = $Domain; $savedRepeats = $Repeats; $savedWait = $WaitSec
    $ScriptPath = $tmp; $Domain = "rr1---sn-test.googlevideo.com"; $Repeats = 5; $WaitSec = 8
    $bytes = Get-LocalScriptBytes
    $ScriptPath = $savedScriptPath; $Domain = $savedDomain; $Repeats = $savedRepeats; $WaitSec = $savedWait
    $txt = [Text.Encoding]::UTF8.GetString($bytes)
    if ($txt -notmatch 'sh /tmp/class_runner\.sh /tmp/list_stage1\.txt rr1---sn-test\.googlevideo\.com 5 8') {
        Remove-Item $tmp -ErrorAction SilentlyContinue
        throw "SelfTest: подмена строки запуска не сработала"
    }
    Remove-Item $tmp -ErrorAction SilentlyContinue
    Write-Host "  подмена строки запуска: OK"

    # 4) команды загрузки: два метода, короткие exec-пакеты (лимит Dropbear ~9000)
    $real = [Text.Encoding]::UTF8.GetBytes(("x" * 9128))
    foreach ($l in (Split-Base64Lines -Bytes $real)) {
        if ($l.Length -gt 76) { throw "SelfTest: строка base64 длиннее 76 символов" }
        if ($l -match "[^A-Za-z0-9+/=]") { throw "SelfTest: в base64 недопустимый символ" }
    }
    $b64Plan = New-UploadB64Commands -Bytes $real
    foreach ($c in $b64Plan.Commands) {
        if ("$c".Length -gt 7500) { throw "SelfTest: exec-пакет base64 длиннее 7500 символов (лимит Dropbear ~9000)" }
    }
    if ($b64Plan.ExpectedSize -ne 9128) { throw "SelfTest: ExpectedSize для base64 неверен" }

    # heredoc-текст: на синтетике с CRLF, кириллицей, пустыми строками и табом
    $synthetic = ("строка с кириллицей №1`r`n`r`n`tpos=1,midsld`n" + ("ab" * 1500) + "`n" + ("последняя"))
    $textPlan = New-UploadTextCommands -Bytes ([Text.Encoding]::UTF8.GetBytes($synthetic))
    foreach ($c in $textPlan.Commands) {
        if ("$c".Length -gt 7500) { throw "SelfTest: heredoc-пакет длиннее 7500 символов" }
    }
    # эмуляция ash: склеиваем heredoc-пакеты (первая строка — head, последняя — тег)
    $rejoined = ""
    foreach ($c in $textPlan.Commands) {
        if ("$c" -match 'echo ZT_UPLOAD_OK') { continue }
        $pl = "$c" -split "`n"
        if ($pl.Count -lt 3) { throw "SelfTest: heredoc-пакет не распознан" }
        if ($pl[0] -notmatch '^cat (>|>>) /tmp/zapret_class_test\.sh <<''ZTTEXT1''$') { throw "SelfTest: заголовок heredoc испорчен: $($pl[0])" }
        if ($pl[$pl.Count - 1] -ne 'ZTTEXT1') { throw "SelfTest: heredoc-пакет не закрыт тегом" }
        $rejoined += (($pl[1..($pl.Count - 2)] -join "`n") + "`n")
    }
    $norm = $synthetic -replace "`r`n", "`n"
    $norm = $norm -replace "`r", "`n"
    $norm = $norm.TrimEnd("`n") + "`n"
    if ($rejoined -ne $norm) { throw "SelfTest: heredoc-склейка не воспроизвела текст" }
    if ($textPlan.ExpectedSize -ne [Text.Encoding]::UTF8.GetByteCount($norm)) { throw "SelfTest: ExpectedSize для text неверен" }

    $launch = New-LaunchCommand
    if ($launch -notmatch 'nohup sh -c ''sh /tmp/zapret_class_test\.sh; echo __ZT_RC_\$\?__''') { throw "SelfTest: команда запуска испорчена" }
    if ($launch -notmatch 'echo __ZT_PID_\$!__') { throw "SelfTest: нет маркера PID" }
    if ($launch.Length -gt 7500) { throw "SelfTest: команда запуска слишком длинная" }
    $launch2 = New-LaunchCommand -NoNohup
    if ($launch2 -match 'nohup') { throw "SelfTest: запасная команда запуска не должна содержать nohup" }

    # 5) живой вывод: недописанная строка удерживается, завершённая — выпускается
    $linesA = @("строка1", "строка2 частичная")
    $r1 = Get-ConfirmedLines -ShownCount 0 -Lines $linesA -Alive $true
    if (@($r1[0]).Count -ne 1 -or $r1[0][0] -ne "строка1" -or $r1[1] -ne 1) { throw "SelfTest: живой вывод — недописанная строка не удержана" }
    $linesB = @("строка1", "строка2 целиком", "хвост частичный")
    $r2 = Get-ConfirmedLines -ShownCount $r1[1] -Lines $linesB -Alive $true
    if (@($r2[0]).Count -ne 1 -or $r2[0][0] -ne "строка2 целиком" -or $r2[1] -ne 2) { throw "SelfTest: живой вывод — завершённая строка не выпущена" }
    $r3 = Get-ConfirmedLines -ShownCount $r2[1] -Lines $linesB -Alive $false
    if (@($r3[0]).Count -ne 1 -or $r3[0][0] -ne "хвост частичный" -or $r3[1] -ne 3) { throw "SelfTest: живой вывод — хвост не допечатан по завершении" }
    $r4 = Get-ConfirmedLines -ShownCount 0 -Lines @() -Alive $true
    if (@($r4[0]).Count -ne 0 -or $r4[1] -ne 0) { throw "SelfTest: живой вывод — пустой опрос сломан" }

    Write-Host ("  генерация exec-команд: OK (base64: {0} пакетов; text: {1} пакетов, склейка идентична)" -f $b64Plan.Commands.Count, $textPlan.Commands.Count)
    Write-Host "  живой вывод (удержание строк): OK"
    Write-Host "Самопроверка пройдена." -ForegroundColor Green
}

# =====================================================================
#  Основная программа
# =====================================================================

function Main {
    if ($SelfTest) { Invoke-SelfTest; return }

    Write-Host "=== Запуск class-теста Zapret2 на роутере ===" -ForegroundColor Cyan
    $bytes = Get-LocalScriptBytes

    # --- Вопросы пользователю ---
    # Адрес проверяем TCP-пингом ДО ввода пароля: если ошиблись адресом,
    # переспрашиваем, не заставляя перезапускать приложение.
    if (-not $RouterIP) {
        $firstAsk = $true
        while ($true) {
            $hint = if ($firstAsk) { "адрес панели управления, Enter = 192.168.1.1" } else { "другой адрес роутера (Enter = 192.168.1.1, 'q' — выход)" }
            $inp = Read-Host "Адрес роутера ($hint)"
            if ($null -eq $inp) { $inp = "" }
            $inp = $inp.Trim()
            if ($inp -match '^[qQ]$') { throw "Отменено пользователем." }
            $RouterIP = if ($inp) { $inp } else { "192.168.1.1" }
            if ($RouterIP -notmatch '^[A-Za-z0-9\.\-]+$') { Write-Host "Адрес выглядит некорректно, попробуйте ещё раз." -ForegroundColor Yellow; continue }
            $firstAsk = $false
            Write-Host ("Проверяю порт {0} на {1}..." -f $Port, $RouterIP) -ForegroundColor DarkGray
            if (Test-RouterPort -HostName $RouterIP -PortNumber $Port) { break }
            Write-Host ""
            Write-Host ("Роутер {0} не отвечает на порт {1} (проверено за 3 c)." -f $RouterIP, $Port) -ForegroundColor Yellow
            Write-Host "Возможные причины: это не тот роутер; SSH выключен (RouterRich: Система -> Администрирование -> SSH); порт SSH изменён." -ForegroundColor Yellow
            Write-Host ""
        }
    }
    elseif (-not (Test-RouterPort -HostName $RouterIP -PortNumber $Port)) {
        throw "Роутер $RouterIP не отвечает на порт $Port (проверено за 3 c).`nПроверьте: 1) адрес роутера; 2) включён ли SSH (RouterRich: Система -> Администрирование -> SSH); 3) не поменяли ли порт SSH."
    }
    if (-not $User) { $u = Read-Host "Логин [root]"; if ($null -eq $u) { $u = "" }; $User = $u.Trim(); if (-not $User) { $User = "root" } }
    if (-not $Password) {
        $sec = Read-Host "Пароль для $User@$RouterIP" -AsSecureString
        $Password = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
                        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
    }
    Write-Host ""
    Write-Host ("Подключение: ssh {0}@{1}:{2}" -f $User, $RouterIP, $Port)

    # ---------- Параметры теста: спросить, если не заданы аргументами ----------
    if (-not $Domain) {
        Write-Host ""
        Write-Host "Параметры теста (Enter = значение по умолчанию):" -ForegroundColor Cyan
        Write-Host "  Подсказка: видео тестируется по ОТДЕЛЬНОМУ узлу rr1---sn-….googlevideo.com" -ForegroundColor DarkGray
        Write-Host "  (F12 -> Network -> фильтр googlevideo -> videoplayback -> первая часть URL до /videoplayback)." -ForegroundColor DarkGray
        $d = Read-Host "  Домен(ы) для теста через пробел [www.youtube.com]"
        $Domain = if ($d) { $d.Trim() } else { "www.youtube.com" }
        if ($Domain -notmatch '^[A-Za-z0-9\.\- ]+$') {
            Write-Host "Домен(ы) выглядят некорректно, использую www.youtube.com." -ForegroundColor Yellow
            $Domain = "www.youtube.com"
        }
    }
    if ($Repeats -le 0) {
        $r = Read-Host "  Повторы каждой стратегии 1-5 [3]"
        if ($r -match '^[1-5]$') { $Repeats = [int]$r } else { $Repeats = 3 }
    }
    if ($WaitSec -le 0) {
        $w = Read-Host "  Ожидание ответа в секундах [2.5, варианты 2.5/5/8/15]"
        if ($w -match '^(2\.5|5|8|15)$') { $WaitSec = [double]$w } else { $WaitSec = 2.5 }
    }
    Write-Host ("Параметры: домен(ы) «{0}», повторов {1}, ожидание {2} с." -f $Domain, $Repeats, $WaitSec)

    $credential = New-Object System.Management.Automation.PSCredential($User, (ConvertTo-SecureString $Password -AsPlainText -Force))
    $session   = $null
    $remotePid = $null
    try {
        $havePosh = Assert-PoshSSH
        $allLines = New-Object System.Collections.Generic.List[string]

        # Список доменов: каждый тестируется ОТДЕЛЬНЫМ прогоном blockcheck2
        # (blockcheck2 v1.0.5.2 принимает только один домен за прогон)
        $domainList = New-Object System.Collections.Generic.List[string]
        foreach ($t in (($Domain -split '\s+') | Where-Object { $_ })) { [void]$domainList.Add($t.Trim()) }
        if ($domainList.Count -eq 0) { [void]$domainList.Add("www.youtube.com") }

        if ($havePosh) {
            try   { $session = Connect-RouterSSH -Credential $credential }
            catch { throw "Не удалось подключиться к $RouterIP`:$Port — $($_.Exception.Message). Проверьте адрес, SSH (порт 22) и пароль." }
            Write-Host "Подключено." -ForegroundColor Green

            $cleanAll      = New-Object System.Collections.Generic.List[string]
            $reportAll     = New-Object System.Collections.Generic.List[string]
            $routerShortAll = New-Object System.Collections.Generic.List[string]
            $routerFullAll  = New-Object System.Collections.Generic.List[string]
            $rc = $null
            $remotePid = $null
            $domNum = 0

            try {
                foreach ($d in $domainList) {
                    $domNum++
                    Write-Host ""
                    Write-Host ("=== ДОМЕН {0} из {1}: {2} ===" -f $domNum, $domainList.Count, $d) -ForegroundColor Cyan

                    # Ядро v2.2 переписывает строку запуска под текущий домен
                    $Bytes = Get-LocalScriptBytes -DomainOverride $d

                    # Загрузка: метод — base64 (если есть на роутере) или heredoc-текст,
                    # при неудаче автоматически пробуем второй способ.
                    function Invoke-UploadPlan {
                        param($Plan)
                        $out = New-Object System.Collections.Generic.List[string]
                        foreach ($cmd in $Plan.Commands) {
                            $r = Invoke-RemoteExec -Session $session -Command $cmd -TimeOutSec 60
                            foreach ($l in @($r.Output)) { [void]$out.Add("$l") }
                            foreach ($l in @($r.Error))  { [void]$out.Add("$l") }
                        }
                        return ,$out
                    }

                    $plans = New-Object System.Collections.Generic.List[object]
                    if (Test-RemoteBase64 -Session $session) {
                        $plans.Add((New-UploadB64Commands -Bytes $Bytes))
                        $plans.Add((New-UploadTextCommands -Bytes $Bytes))
                    }
                    else {
                        Write-Host "base64 на роутере нет — загружаю текстом через heredoc." -ForegroundColor DarkGray
                        $plans.Add((New-UploadTextCommands -Bytes $Bytes))
                        $plans.Add((New-UploadB64Commands -Bytes $Bytes))
                    }

                    $remoteSize = $null
                    $lastUpOut = @()
                    foreach ($plan in $plans) {
                        Write-Host ("Загрузка скрипта ({0}, {1} пакетов)..." -f $plan.Mode, $plan.Commands.Count) -ForegroundColor DarkGray
                        $upOut = Invoke-UploadPlan -Plan $plan
                        $lastUpOut = @($upOut)
                        $remoteSize = Confirm-Upload -OutLines $lastUpOut -ExpectedSize $plan.ExpectedSize
                        if ($null -ne $remoteSize) { break }
                        Write-Host "Способ «$($plan.Mode)» не подтвердился, пробую другой..." -ForegroundColor DarkGray
                    }
                    if ($null -eq $remoteSize) {
                        throw "Загрузка не подтвердена ни одним способом (нет $UploadOkMark или размер не совпал). Вывод: $($lastUpOut -join ' | ')"
                    }
                    Write-Host ("Скрипт загружен: {0} ({1} байт, метод {2}). Запускаю тест..." -f $RemoteScriptPath, $remoteSize, $plan.Mode) -ForegroundColor Green

                    # Фоновый запуск + опрос вывода.
                    $useNohup = $true
                    $launched = $false
                    $launchOut = @()
                    for ($attempt = 1; $attempt -le 2; $attempt++) {
                        $r = Invoke-RemoteExec -Session $session -Command (New-LaunchCommand -NoNohup:(-not $useNohup)) -TimeOutSec 30
                        $launchOut = @($r.Output) + @($r.Error)
                        $remotePid = $null
                        foreach ($l in $launchOut) { if ("$l" -match '__ZT_PID_(\d+)__') { $remotePid = $Matches[1] } }
                        if (-not $remotePid) { break }
                        Start-Sleep -Seconds 2   # дать тесту стартовать
                        if (Test-RemotePidAlive -Session $session -PidToCheck $remotePid) { $launched = $true; break }
                        if ($useNohup) {
                            Write-Host "Процесс умер сразу (вероятно, на прошивке нет nohup). Повторяю запуск без него..." -ForegroundColor DarkGray
                            $useNohup = $false
                        }
                        else {
                            $tail = Invoke-RemoteExec -Session $session -Command ("cat " + $RemoteOutPath + " 2>/dev/null") -TimeOutSec 15
                            $tailText = (@($tail.Output) -join "`n")
                            throw ("Тест завершился сразу после запуска. Вывод на роутере: " + ($tailText -replace "\n", " | "))
                        }
                    }
                    if (-not $launched -or -not $remotePid) {
                        throw "Не удалось запустить тест в фоне. Вывод: $($launchOut -join ' | ')"
                    }
                    Write-Host "Тест запущен на роутере (PID $remotePid). Живой вывод:" -ForegroundColor Green
                    Write-Host "---------------------------------------------"
                    $domLines = Invoke-PollRun -Session $session -RemotePid $remotePid -MaxRunMinutes $MaxMinutes
                    if (-not $domLines -or @($domLines).Count -eq 0) {
                        throw "Тест завершился без вывода: фоновый процесс, вероятно, был убит при закрытии SSH-канала. Запустите ещё раз; если повторится — выполните на роутере вручную: sh $RemoteScriptPath"
                    }
                    # Вывод домена — в общий лог (оттуда Read-ReportBlock берёт отчёт)
                    foreach ($l in @($domLines)) { [void]$allLines.Add("$l") }

                    # Забираем логи blockcheck этого домена
                    Write-Host "Забираю логи blockcheck с роутера (/tmp/class_test.log.short и /tmp/class_test.log)..." -ForegroundColor DarkGray
                    $rs = Fetch-RemoteFile -Session $session -Path "/tmp/class_test.log.short"
                    $rf = Fetch-RemoteFile -Session $session -Path "/tmp/class_test.log"
                    [void]$routerShortAll.Add(("=== ДОМЕН: $d ==="))
                    foreach ($l in $rs) { [void]$routerShortAll.Add("$l") }
                    [void]$routerFullAll.Add(("=== ДОМЕН: $d ==="))
                    foreach ($l in $rf) { [void]$routerFullAll.Add("$l") }
                }
            }
            catch {
                if ($session -and $remotePid) {
                    # $remotePid — PID обёртки sh -c; сам script.sh живёт отдельным
                    # процессом. Убиваем оба: TERM к script.sh срабатывает на его
                    # trap (v7), и Zapret2 возвращается сразу. [z] — чтобы pgrep
                    # не нашёл собственную командную строку.
                    $killCmd = 'kill $(pgrep -f "[c]lass_runner.sh") ' + $remotePid + ' 2>/dev/null'
                    try { [void](Invoke-RemoteExec -Session $session -Command $killCmd -TimeOutSec 15) } catch { }
                }
                throw "Ошибка во время работы с роутером: $($_.Exception.Message)"
            }
        }
        else {
            $plink = Find-Plink
            if (-not $plink) {
                throw "Нет ни Posh-SSH, ни plink.exe. Установите Posh-SSH вручную: Install-Module Posh-SSH -Scope CurrentUser, либо положите plink.exe рядом со скриптом (на Linux/macOS достаточно pwsh + Posh-SSH)."
            }
            $allLines = $null
            # plink: каждый домен — отдельный полный прогон (upload+run+fetch)
            $ErrorActionPreference = "Continue"
            foreach ($d in $domainList) {
                Write-Host ""
                Write-Host ("=== ДОМЕН: {0} ===" -f $d) -ForegroundColor Cyan
                $bytes = Get-LocalScriptBytes -DomainOverride $d
                $allLines = Invoke-PlinkRun -PlinkPath $plink -PlainPassword $Password -Bytes $bytes
                Write-Host "Забираю логи blockcheck с роутера..." -ForegroundColor DarkGray
                $rs = & $plink -ssh -P $Port -pw $Password -l $User -batch $RouterIP "cat /tmp/class_test.log.short 2>/dev/null" 2>&1
                $rf = & $plink -ssh -P $Port -pw $Password -l $User -batch $RouterIP "cat /tmp/class_test.log 2>/dev/null" 2>&1
                [void]$routerShortAll.Add(("=== ДОМЕН: $d ==="))
                foreach ($l in $rs) { [void]$routerShortAll.Add("$l") }
                [void]$routerFullAll.Add(("=== ДОМЕН: $d ==="))
                foreach ($l in $rf) { [void]$routerFullAll.Add("$l") }
            }
        }

        # Отделить служебные строки (в одном месте, для всех доменов)
        $rc = $null
        $clean = New-Object System.Collections.Generic.List[string]
        foreach ($l in $allLines) {
            if ($l -match '^__ZT_RC_(\d+)__') { $rc = [int]$Matches[1]; continue }
            if ($l -match '^__ZT_PID_\d+__') { continue }
            if ($l -match '^__ZT_SIZE_\d+__') { continue }
            if ($l -match '^__ZT_ALIVE_\d+__') { continue }
            if ($l -match $ReUploadOk) { continue }
            [void]$clean.Add($l)
        }
        if ($null -ne $rc -and $rc -ne 0) {
            Write-Warning "Тест завершился с кодом $rc (см. вывод выше)."
        }

        $report = Read-ReportBlock -Lines $clean.ToArray()

        # Логи blockcheck остаются на роутере в /tmp — забираем их локально,
        # чтобы в папке результатов был полноценный отчёт, а не только консоль.
        $routerShort = @()
        $routerFull  = @()
        if ($session) {
            Write-Host "Забираю логи blockcheck с роутера (/tmp/class_test.log.short и /tmp/class_test.log)..." -ForegroundColor DarkGray
            $routerShort = Fetch-RemoteFile -Session $session -Path "/tmp/class_test.log.short"
            $routerFull  = Fetch-RemoteFile -Session $session -Path "/tmp/class_test.log"
            if ($routerShort.Count -gt 0) { Write-Host ("  краткий лог: {0} строк" -f $routerShort.Count) }
            if ($routerFull.Count  -gt 0) { Write-Host ("  полный лог:  {0} строк" -f $routerFull.Count) }
        }

        # Результаты — рядом с запущенным файлом (или в текущей папке)
        $baseDir = if ($BaseDir) { $BaseDir } elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
        $saveDir = Join-Path $baseDir "zapret_class_test_results"
        Show-Result -AllLines $clean.ToArray() -ReportLines $report -SaveDir $saveDir -RouterShortLines $routerShort -RouterFullLines $routerFull
    }
    finally {
        if ($session) {
            try   { Remove-SSHSession -SSHSession $session -ErrorAction Stop | Out-Null }
            catch { try { Remove-SSHSession -SessionId $session.SessionId -ErrorAction Stop | Out-Null } catch { } }
        }
    }
}

try {
    Main
}
catch {
    Write-Host ""
    Write-Host ("ОШИБКА: {0}" -f $_.Exception.Message) -ForegroundColor Red
    $msg = $_.Exception.Message
    if ($msg -match 'System\.Numerics\.Vectors') {
        Write-Host "Это несовместимость Posh-SSH 3.x с данной версией .NET. Установите" -ForegroundColor DarkGray
        Write-Host ".NET Framework 4.8 или запустите скрипт в PowerShell 7 (winget install Microsoft.PowerShell)." -ForegroundColor DarkGray
    }
    elseif ($msg -match 'aborted by the server|отменено сервером|aborted') {
        Write-Host "Соединение оборвал сам роутер. Обычно помогает повторный запуск;" -ForegroundColor DarkGray
        Write-Host "если повторяется — проверьте, не разрывает ли прошивка SSH-сессии." -ForegroundColor DarkGray
    }
    elseif ($msg -match 'не отвечает на порт') {
        Write-Host "SSH на роутере выключен или порт другой." -ForegroundColor DarkGray
    }
    elseif ($msg -match 'Не удалось подключиться') {
        Write-Host "Проверьте: SSH включён (порт 22), пользователь обычно root," -ForegroundColor DarkGray
        Write-Host "пароль — от панели управления роутера." -ForegroundColor DarkGray
    }
    if (-not $NoPause) { [void](Read-Host "Нажмите Enter для выхода") }
    exit 1
}
if (-not $NoPause -and -not $SelfTest) { [void](Read-Host "Готово. Нажмите Enter для выхода") }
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

