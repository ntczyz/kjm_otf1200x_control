# ============================================================
#  链路 + 对面开机状态检测 / 基线保存
#
#  用法：
#    .\check-link.ps1                 # 检测：本端模块 + 对面 AG-1305 是否开机
#    .\check-link.ps1 -SaveBaseline   # 保存当前状态为基线
#    .\check-link.ps1 -Json           # 输出 JSON（供程序调用）
#
#  判定逻辑：
#    - 本端 TPUNB 模块用 +++/AT 探测（配置模式）
#    - 对面 AG-1305 用状态帧 01 41 C0 10 探测（透传模式）
#    - 全部无响应 => 对面未开机 / 射频源断电 / 串口线断
# ============================================================
param(
    [string]$ComPort = 'COM9',
    [int]$BaudRate = 19200,
    [string]$BaselinePath = 'C:\Users\endmin\Documents\Deepseek\scripts\device-baseline.json',
    [int]$ProbeAttempts = 6,
    [int]$ProbeTimeoutMs = 2000,
    [switch]$SaveBaseline,
    [switch]$Json
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Get-Crc([byte[]]$Data) {
    $crc = 0xFFFF
    foreach ($o in $Data) {
        $crc = $crc -bxor $o
        for ($b = 0; $b -lt 8; $b++) {
            $low = $crc -band 1
            $crc = $crc -shr 1
            if ($low) { $crc = $crc -bxor 0xA001 }
        }
    }
    return $crc -band 0xFFFF
}
function Drain($sp, [int]$ms, [int]$quiet = 350) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $last = 0
    while ($sw.ElapsedMilliseconds -lt $ms) {
        $buf = New-Object 'System.Byte[]' 256
        $n = 0
        try { $n = $sp.Read($buf, 0, 256) } catch { $n = 0 }
        if ($n -gt 0) { for ($i=0; $i -lt $n; $i++) { $acc.Add($buf[$i]) }; $last = $sw.ElapsedMilliseconds }
        else { if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt $quiet) { break }; Start-Sleep -Milliseconds 8 }
    }
    return ,$acc.ToArray()
}
function Asc([byte[]]$b) { return (-join ($b | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })) }

$report = [ordered]@{
    timestamp      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    port           = $ComPort
    module_ok      = $false
    module_config  = $null
    far_online     = $false
    far_state      = $null
    latency_ms     = $null
    rf_on          = $null
    verdict        = ''
    baseline_match = $null
}

# ---------- 1) 探测对面 AG-1305（透传模式发状态帧） ----------
$probeOK = $false
$lastState = $null
$lat = $null
$portExists = ([System.IO.Ports.SerialPort]::GetPortNames()) -contains $ComPort
if ($portExists) {
    try {
        $sp = New-Object System.IO.Ports.SerialPort($ComPort, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp.ReadTimeout = 500; $sp.WriteTimeout = 1000
        $sp.DtrEnable = $true; $sp.RtsEnable = $true
        $sp.Open()
        Start-Sleep -Milliseconds 400
        $body = @(1, 0x41); $c = Get-Crc ([byte[]]$body)
        $req = [byte[]]$body + [byte[]](($c -band 0xFF), (($c -shr 8) -band 0xFF))
        for ($i = 1; $i -le $ProbeAttempts; $i++) {
            try { $sp.DiscardInBuffer() } catch {}
            $sp.Write($req, 0, $req.Length)
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $rx = New-Object System.Collections.Generic.List[byte]
            while ($sw.ElapsedMilliseconds -lt $ProbeTimeoutMs -and $rx.Count -lt 40) {
                while ($sp.BytesToRead -gt 0 -and $rx.Count -lt 40) { $rx.Add([byte]$sp.ReadByte()) }
                if ($rx.Count -lt 40) { Start-Sleep -Milliseconds 3 }
            }
            $arr = $rx.ToArray()
            if ($arr.Length -ge 40 -and $arr[0] -eq 1 -and $arr[1] -eq 0x41) {
                if ((Get-Crc ($arr[0..37])) -eq ($arr[38] + 256 * $arr[39])) {
                    $probeOK = $true
                    $lat = $sw.ElapsedMilliseconds
                    $lastState = [ordered]@{
                        rf_on      = [bool]($arr[27] -band 8)
                        interlock  = [bool](($arr[27] -band 6) -ne 0)
                        auto       = [bool]($arr[29] -band 8)
                        set_w      = (($arr[9] * 256 + $arr[10]) / 10.0)
                        forward_w  = (($arr[3] * 256 + $arr[4]) / 10.0)
                        reflected_w= (($arr[6] * 256 + $arr[7]) / 10.0)
                        t_percent  = (($arr[33] * 256 + $arr[34]) / 100.0)
                        l_percent  = (($arr[36] * 256 + $arr[37]) / 100.0)
                        fault      = $arr[31]
                    }
                    break
                }
            }
            Start-Sleep -Milliseconds 350
        }
        $sp.Close(); $sp.Dispose()
    } catch { }
}

# ---------- 2) 探测本端模块（+++ 进配置模式） ----------
if ($portExists) {
    try {
        $sp2 = New-Object System.IO.Ports.SerialPort($ComPort, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp2.ReadTimeout = 500; $sp2.WriteTimeout = 1000
        $sp2.DtrEnable = $true; $sp2.RtsEnable = $true
        $sp2.Open()
        Start-Sleep -Milliseconds 1500
        $e = [System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
        try { $sp2.DiscardInBuffer() } catch {}
        $sp2.Write($e, 0, $e.Length)
        Start-Sleep -Milliseconds 1500
        $r = Asc (Drain $sp2 1400)
        if ($r) {
            $report.module_ok = $true
            $cfg = [ordered]@{}
            foreach ($q in @('AT+VER?','AT+ADDR?','AT+FREQ?','AT+SYMBOL?','AT+PWR?','AT+UART?')) {
                try { $sp2.DiscardInBuffer() } catch {}
                $b = [System.Text.Encoding]::ASCII.GetBytes($q + "`r`n")
                $sp2.Write($b, 0, $b.Length)
                Start-Sleep -Milliseconds 650
                $v = Asc (Drain $sp2 1300)
                $cfg[$q.Replace('AT+','').Replace('?','')] = $v
            }
            $report.module_config = $cfg
            $x = [System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
            $sp2.Write($x, 0, $x.Length)
            Start-Sleep -Milliseconds 900
            [void](Drain $sp2 700)
        }
        $sp2.Close(); $sp2.Dispose()
    } catch { }
}

$report.far_online = $probeOK
$report.far_state = $lastState
$report.latency_ms = $lat
if ($null -ne $lastState) { $report.rf_on = $lastState.rf_on }

# ---------- 3) 判定 ----------
if (-not $portExists) {
    $report.verdict = 'NO_PORT: COM 口不存在（本端适配器未插）'
} elseif (-not $report.module_ok -and -not $probeOK) {
    $report.verdict = 'BOTH_DOWN: 本端模块和对面都无响应'
} elseif (-not $report.module_ok) {
    $report.verdict = 'MODULE_NO_AT: 对面在线但本端模块不进配置模式（可能已在配置模式）'
} elseif (-not $probeOK) {
    $report.verdict = 'FAR_OFF: 本端正常，对面未开机（射频源断电 / 串口线断 / 对面模块断电）'
} else {
    $report.verdict = 'ONLINE: 对面已开机，通讯正常'
}

# ---------- 4) 与基线比较 ----------
if (Test-Path $BaselinePath) {
    try {
        $base = Get-Content $BaselinePath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($probeOK -and $null -ne $lastState) {
            $diffs = @()
            foreach ($k in 'set_w','fault') {
                if (($null -ne $base.far_state.$k) -and ($base.far_state.$k -ne $lastState[$k])) {
                    $diffs += ("${k}: 基线 " + $base.far_state.$k + " → 现在 " + $lastState[$k])
                }
            }
            $report.baseline_match = ($diffs.Count -eq 0)
            if ($diffs.Count -gt 0) { $report['baseline_diffs'] = $diffs }
        }
    } catch { }
}

# ---------- 5) 保存基线 ----------
if ($SaveBaseline) {
    if ($probeOK -and $report.module_ok) {
        $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $BaselinePath -Encoding UTF8
        Write-Host ('基线已保存: ' + $BaselinePath)
    } else {
        Write-Host '基线保存失败：必须对面在线且本端模块正常时才能保存' -ForegroundColor Yellow
    }
}

# ---------- 6) 输出 ----------
if ($Json) {
    $report | ConvertTo-Json -Depth 6
    exit 0
}

Write-Host ''
if ($report.module_ok) {
    Write-Host '本端 TPUNB 模块: ✅ 正常' -ForegroundColor Green
    if ($report.module_config) {
        foreach ($k in $report.module_config.Keys) { Write-Host ('   ' + $k.PadRight(7) + ' : ' + $report.module_config[$k]) }
    }
} else {
    Write-Host '本端 TPUNB 模块: ❌ 无响应' -ForegroundColor Red
}
Write-Host ''
if ($probeOK) {
    Write-Host ('对面 AG-1305: ✅ 已开机（延迟 ' + $lat + ' ms）') -ForegroundColor Green
    Write-Host ('   RFOn=' + $lastState.rf_on + '  Interlock=' + $lastState.interlock + '  Auto=' + $lastState.auto + '  SetW=' + $lastState.set_w + 'W')
    Write-Host ('   Fwd=' + $lastState.forward_w + 'W  Ref=' + $lastState.reflected_w + 'W  T=' + $lastState.t_percent + '  L=' + $lastState.l_percent + '  Fault=' + $lastState.fault)
    if ($lastState.rf_on) { Write-Host '   ⚠ 射频正在输出！' -ForegroundColor Red }
    if ($lastState.fault -ne 0) { Write-Host ('   ⚠ 存在故障位 ' + $lastState.fault) -ForegroundColor Red }
} else {
    Write-Host '对面 AG-1305: ❌ 未开机 / 无响应' -ForegroundColor Red
    Write-Host '   可能原因：射频源电源开关没开、对面模块断电、串口线断'
}
Write-Host ''
Write-Host ('判定: ' + $report.verdict)
if ($null -ne $report.baseline_match) {
    Write-Host ('与基线比较: ' + $(if ($report.baseline_match) { '✅ 一致' } else { '⚠ 有差异' }))
    if ($report.Contains('baseline_diffs')) { $report['baseline_diffs'] | ForEach-Object { Write-Host ('   ' + $_) } }
}
