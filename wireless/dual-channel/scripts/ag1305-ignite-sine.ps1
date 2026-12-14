# ============================================================
#  AG-1305 起辉 + 自动匹配重找 + 20-50W 正弦
#  适配 TPUNB 无线链路（模块侧 19200 8N1）
#
#  阶段1 IGNITE   匹配器锁定(手动)，射频 20->40W 快速升，允许反射 <= IgniteRefLimit(25W)
#  阶段2 RETUNE   切自动匹配，等待反射降到 RetuneTarget(5W) 以下并稳定
#  阶段3 SINE     20->50W 正弦 60s；反射 >= SineRefLimit(15W) 连续3点 或 >= HardRefLimit(25W) 立即中止
#  收尾：关射频 -> 连续回读3次确认 -> 恢复自动模式 -> 设定值回 20W
# ============================================================
param(
    [string]$ComPort = 'COM9',
    [int]$BaudRate = 19200,
    [double]$StartT = 85.8,
    [double]$StartL = 64.0,
    [int]$IgniteW = 40,
    [double]$IgniteSeconds = 6.0,
    [double]$IgniteRefLimit = 25.0,
    [double]$RetuneSeconds = 30.0,
    [double]$RetuneTarget = 5.0,
    [double]$RetuneRefLimit = 25.0,
    [int]$MinW = 20,
    [int]$PeakW = 50,
    [double]$PeriodSec = 10.0,
    [double]$DurationSec = 60.0,
    [double]$SineRefLimit = 15.0,
    [double]$HardRefLimit = 25.0,
    [switch]$RequireIgnitionSpike,
    [switch]$AbortOnAcLoss,
    [int]$MinBatteryPct = 20,
    [string]$OutputPath = ''
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not $OutputPath) {
    $OutputPath = Join-Path 'C:\Users\endmin\Documents\Deepseek\scripts' ('ag1305-ignite-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv')
}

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

$link = [IO.Ports.SerialPort]::new($ComPort, $BaudRate, [IO.Ports.Parity]::None, 8, [IO.Ports.StopBits]::One)
$link.ReadTimeout = 1200; $link.WriteTimeout = 1000
$link.Handshake = 'None'; $link.DtrEnable = $true; $link.RtsEnable = $true

$log = New-Object System.Collections.Generic.List[string]
function Say([string]$m) {
    $line = (Get-Date -Format 'HH:mm:ss.fff') + '  ' + $m
    Write-Host $line; $log.Add($line)
    OpsLog $m
}

# ---- 逐操作日志：每条立即落盘，掉电也不丢 ----
$script:opsLogPath = $OutputPath + '.ops.log'
function OpsLog([string]$msg) {
    try {
        $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
        Add-Content -LiteralPath $script:opsLogPath -Encoding UTF8 -Value ($stamp + "  " + $msg)
    } catch {}
}
function Get-PowerText {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        $p = [System.Windows.Forms.SystemInformation]::PowerStatus
        return ('AC=' + $p.PowerLineStatus + ' Batt=' + [math]::Round($p.BatteryLifePercent*100) + '%')
    } catch { return 'AC=?' }
}
function Assert-Power([string]$where) {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    $p = [System.Windows.Forms.SystemInformation]::PowerStatus
    $ac = ($p.PowerLineStatus -eq 'Online')
    $pct = [math]::Round($p.BatteryLifePercent * 100)
    OpsLog ("[POWER] " + $where + "  AC=" + $ac + "  Batt=" + $pct + "%")
    if (-not $ac) {
        OpsLog "[POWER] !! 交流电丢失 —— 立即中止"
        throw ('交流电丢失（电池 ' + $pct + '%），立即中止')
    }
    if ($AbortOnAcLoss -and $pct -lt $MinBatteryPct) {
        OpsLog ("[POWER] !! 电量 " + $pct + "% 低于阈值 " + $MinBatteryPct + "% —— 立即中止")
        throw ('电量 ' + $pct + '% 低于安全阈值 ' + $MinBatteryPct + '%，立即中止')
    }
}

function ExchangeOnce([byte]$Code, [string]$Phase, [byte[]]$Payload = @()) {
    [byte[]]$body = @(1, $Code) + $Payload
    $crc = Get-Crc $body
    [byte[]]$req = $body + [byte[]](($crc -band 0xFF), (($crc -shr 8) -band 0xFF))
    OpsLog ("[TX] " + $Phase.PadRight(16) + " " + (($req | ForEach-Object { $_.ToString('X2') }) -join ' '))
    try { $link.DiscardInBuffer() } catch {}
    $link.Write($req, 0, $req.Length)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $rx = New-Object System.Collections.Generic.List[byte]
    while ($sw.ElapsedMilliseconds -lt 1200 -and $rx.Count -lt 40) {
        while ($link.BytesToRead -gt 0 -and $rx.Count -lt 40) { $rx.Add([byte]$link.ReadByte()) }
        if ($rx.Count -lt 40) { [Threading.Thread]::Sleep(3) }
    }
    $arr = $rx.ToArray()
    if ($arr.Length -ne 40 -or $arr[0] -ne 1) {
        OpsLog ("[RX] " + $Phase.PadRight(16) + " FAIL n=" + $arr.Length + " (" + $sw.ElapsedMilliseconds + "ms)")
        Say ("    [$Phase] 无有效帧 n=" + $arr.Length); return $null
    }
    if ((Get-Crc ($arr[0..37])) -ne ($arr[38] + 256 * $arr[39])) {
        OpsLog ("[RX] " + $Phase.PadRight(16) + " CRC_FAIL (" + $sw.ElapsedMilliseconds + "ms)")
        Say ("    [$Phase] CRC 错"); return $null
    }
    $res = [pscustomobject]@{
        RFOn=[bool]($arr[27] -band 8); Interlock=[bool](($arr[27] -band 6) -ne 0); Auto=[bool]($arr[29] -band 8)
        SetW=($arr[9]*256+$arr[10])/10.0; ForwardW=($arr[3]*256+$arr[4])/10.0; ReflectedW=($arr[6]*256+$arr[7])/10.0
        T=($arr[33]*256+$arr[34])/100.0; L=($arr[36]*256+$arr[37])/100.0; Fault=$arr[31]
    }
    OpsLog ("[RX] " + $Phase.PadRight(16) + " OK (" + $sw.ElapsedMilliseconds + "ms) RF=" + $res.RFOn + " SetW=" + $res.SetW + " Fwd=" + $res.ForwardW + " Ref=" + $res.ReflectedW + " T=" + $res.T + " L=" + $res.L + " Fault=" + $res.Fault)
    return $res
}

# 无线链路会偶发丢包：失败自动重试 3 次
function Exchange([byte]$Code, [string]$Phase, [byte[]]$Payload = @()) {
    for ($try = 1; $try -le 3; $try++) {
        $r = ExchangeOnce $Code $Phase $Payload
        if ($null -ne $r) { return $r }
        if ($try -lt 3) { [Threading.Thread]::Sleep(120) }
    }
    Say ("    [$Phase] 连续 3 次无有效帧")
    return $null
}

$rows = New-Object System.Collections.Generic.List[object]
$csvHeaderWritten = $false
function Sample([string]$ph, [double]$t, [double]$cmd, $s) {
    $row = [pscustomobject]@{
        phase=$ph; t_s=[math]::Round($t,3); cmd_w=[math]::Round($cmd,1)
        rf_on=$s.RFOn; auto=$s.Auto; set_w=$s.SetW; fwd_w=$s.ForwardW; ref_w=$s.ReflectedW
        T_pct=$s.T; L_pct=$s.L; fault=$s.Fault
    }
    $rows.Add($row)
    # 逐点追加，便于实时监控
    try {
        if (-not $script:csvHeaderWritten) {
            Set-Content -LiteralPath $OutputPath -Encoding UTF8 -Value 'phase,t_s,cmd_w,rf_on,auto,set_w,fwd_w,ref_w,T_pct,L_pct,fault'
            $script:csvHeaderWritten = $true
        }
        $line = @($ph,
                  ([math]::Round($t,3).ToString([Globalization.CultureInfo]::InvariantCulture)),
                  ([math]::Round($cmd,1).ToString([Globalization.CultureInfo]::InvariantCulture)),
                  $s.RFOn, $s.Auto,
                  ($s.SetW.ToString([Globalization.CultureInfo]::InvariantCulture)),
                  ($s.ForwardW.ToString([Globalization.CultureInfo]::InvariantCulture)),
                  ($s.ReflectedW.ToString([Globalization.CultureInfo]::InvariantCulture)),
                  ($s.T.ToString([Globalization.CultureInfo]::InvariantCulture)),
                  ($s.L.ToString([Globalization.CultureInfo]::InvariantCulture)),
                  $s.Fault) -join ','
        Add-Content -LiteralPath $OutputPath -Encoding UTF8 -Value $line
    } catch {}
}
function SetW([int]$watts, [string]$ph) {
    $tenths = $watts * 10
    return (Exchange 0x42 $ph @([byte](($tenths -shr 8) -band 0xFF), [byte]($tenths -band 0xFF)))
}

$confirmedOff = $null
$reason = ''
$peakRef = 0.0
$peakFwd = 0.0
$ignited = $false
$retuned = $false
$clock = [Diagnostics.Stopwatch]::StartNew()

try {
    $link.Open()
    OpsLog ("[OPEN] " + $ComPort + " " + $BaudRate + " 8N1")
    Say ("串口已开 " + $ComPort + " " + $BaudRate + " 8N1")
    Assert-Power 'after_open'

    $b = Exchange 0x41 'baseline'
    if ($null -eq $b) { throw '基线读取失败' }
    Say ("基线: RFOn=" + $b.RFOn + " Auto=" + $b.Auto + " SetW=" + $b.SetW + " T=" + $b.T + " L=" + $b.L + " Fault=" + $b.Fault)
    if ($b.RFOn) { throw '基线时射频是开的' }
    if ($b.Fault -ne 0) { throw ('基线有故障 fault=' + $b.Fault) }

    # ---------- 阶段1: 起辉 ----------
    Say '=== 阶段1: 起辉（匹配器锁定，20->' + $IgniteW + 'W）==='
    if ($b.Auto) {
        $m = Exchange 0x4C 'lock_matcher' @(1)
        if ($null -eq $m -or $m.Auto) { throw '切手动锁定失败' }
        Say '  匹配器已锁定'
    }

    Assert-Power 'before_enable'
    $s = Exchange 0x43 'enable'
    if ($null -eq $s) { throw '开射频无应答' }
    Sample 'ignite' 0 $MinW $s
    if (-not $s.RFOn) { throw '开射频失败' }
    Say ("  射频已开: SetW=" + $s.SetW + " T=" + $s.T + " L=" + $s.L)

    if ($IgniteW -eq $MinW) {
        # ---- 20W 原地起辉：保持 20W，等待反射突变 ----
        Say ("  20W 原地起辉，最长等 " + $IgniteSeconds + " 秒")
        $igDeadline = $clock.Elapsed.TotalSeconds + $IgniteSeconds
        while ($clock.Elapsed.TotalSeconds -lt $igDeadline) {
            $s = Exchange 0x41 'ignite_hold'
            if ($null -eq $s) { throw '起辉保持无应答' }
            Sample 'ignite' $clock.Elapsed.TotalSeconds $MinW $s
            $peakRef = [math]::Max($peakRef, $s.ReflectedW)
            $peakFwd = [math]::Max($peakFwd, $s.ForwardW)
            if (-not $s.RFOn -or $s.Fault -ne 0) { $reason = 'device_state_changed'; throw '设备状态异常' }
            if ($s.ReflectedW -ge $IgniteRefLimit) {
                $reason = ('ignition_reflection ref=' + $s.ReflectedW + 'W')
                throw ('起辉窗口反射 ' + $s.ReflectedW + ' W 超过 ' + $IgniteRefLimit + ' W')
            }
            if ($s.ReflectedW -ge 5) {
                $ignited = $true
                Say ("  ⚡ 检测到反射突变 " + $s.ReflectedW + "W @ " + [math]::Round($clock.Elapsed.TotalSeconds,1) + "s —— 等离子体已点着")
                break
            }
            Say ("    " + [math]::Round($clock.Elapsed.TotalSeconds,1) + "s  正向 " + $s.ForwardW + "W  反射 " + $s.ReflectedW + "W")
        }
        if (-not $ignited) { Say ("  反射无突变 —— 注意：自动匹配会吸收点火瞬变，反射为 0 不代表没点火，须以目视辉光为准") }
    } else {
        $steps = @(20, 24, 28, 32, 36, $IgniteW) | Select-Object -Unique
        foreach ($w in $steps) {
            if ($clock.Elapsed.TotalSeconds -gt $IgniteSeconds) { break }
            $s = SetW $w 'ignite_ramp'
            if ($null -eq $s) { throw '升功率无应答' }
            Sample 'ignite' $clock.Elapsed.TotalSeconds $w $s
            $peakRef = [math]::Max($peakRef, $s.ReflectedW)
            $peakFwd = [math]::Max($peakFwd, $s.ForwardW)
            if (-not $s.RFOn -or $s.Fault -ne 0) { $reason = 'device_state_changed'; throw '设备状态异常' }
            if ($s.ReflectedW -ge $IgniteRefLimit) { $reason = ('ignition_reflection ref=' + $s.ReflectedW + 'W'); throw ('起辉窗口反射 ' + $s.ReflectedW + ' W 超过 ' + $IgniteRefLimit + ' W') }
            Say ("  " + $w + "W -> 正向 " + $s.ForwardW + "W 反射 " + $s.ReflectedW + "W")
        }
    }

    $igDeadline = $clock.Elapsed.TotalSeconds + 2.0
    while ($clock.Elapsed.TotalSeconds -lt $igDeadline) {
        $s = Exchange 0x41 'ignite_hold'
        if ($null -eq $s) { throw '维持阶段无应答' }
        Sample 'ignite' $clock.Elapsed.TotalSeconds $IgniteW $s
        $peakRef = [math]::Max($peakRef, $s.ReflectedW)
        $peakFwd = [math]::Max($peakFwd, $s.ForwardW)
        if ($s.ReflectedW -ge $IgniteRefLimit) { $reason = 'ignition_reflection'; throw ('起辉窗口反射 ' + $s.ReflectedW + ' W') }
    }
    if ($peakRef -ge 5) { $ignited = $true }
    Say ("起辉阶段结束: 峰值正向 " + $peakFwd + "W 峰值反射 " + $peakRef + "W  (" + $(if($ignited){'检测到阻抗突变，已起辉'}else{'反射一直很低'}) + ")")
    if ($RequireIgnitionSpike -and -not $ignited) {
        $reason = ('no_ignition_spike peakRef=' + $peakRef + 'W')
        throw ('未检测到起辉反射突变（峰值反射 ' + $peakRef + ' W）—— 等离子体未点着，中止本组')
    }

    # ---------- 阶段2: 切自动匹配重找 ----------
    Say '=== 阶段2: 切自动匹配，等待重找匹配点 ==='
    $a = Exchange 0x4C 'auto_matcher' @(0)
    if ($null -eq $a -or -not $a.Auto) { Say '  ⚠ 切自动匹配失败，保持手动继续' }
    else { Say '  已切自动匹配' }

    $rtDeadline = $clock.Elapsed.TotalSeconds + $RetuneSeconds
    $good = 0
    $last = $null
    while ($clock.Elapsed.TotalSeconds -lt $rtDeadline) {
        $last = Exchange 0x41 'retune'
        if ($null -eq $last) { throw '重找阶段无应答' }
        Sample 'retune' $clock.Elapsed.TotalSeconds $IgniteW $last
        $peakRef = [math]::Max($peakRef, $last.ReflectedW)
        if (-not $last.RFOn -or $last.Fault -ne 0) { $reason = 'device_state_changed'; throw '设备状态异常' }
        if ($last.ReflectedW -ge $RetuneRefLimit) { $reason = ('retune_reflection ref=' + $last.ReflectedW + 'W'); throw ('重找阶段反射 ' + $last.ReflectedW + ' W 超过 ' + $RetuneRefLimit + ' W') }
        if ($last.ReflectedW -le $RetuneTarget) { $good++ } else { $good = 0 }
        if ($good -ge 3) { $retuned = $true; break }
    }
    if ($retuned) { Say ("  ✅ 匹配已收敛: T=" + $last.T + " L=" + $last.L + " 反射=" + $last.ReflectedW + "W") }
    else { Say ("  ⚠ " + $RetuneSeconds + " 秒内未收敛到 " + $RetuneTarget + "W 以下，当前 T=" + $last.T + " L=" + $last.L + " 反射=" + $last.ReflectedW + "W") }

    # ---------- 阶段3: 正弦 ----------
    Say '=== 阶段3: 20->' + $PeakW + 'W 正弦 ' + $DurationSec + 's ==='
    $amp = ($PeakW - $MinW) / 2.0
    $waveStart = $clock.Elapsed.TotalSeconds
    $cmdW = $IgniteW
    $badRef = 0
    $lastSay = -99
    while (($clock.Elapsed.TotalSeconds - $waveStart) -lt $DurationSec) {
        $tAbs = $clock.Elapsed.TotalSeconds          # 绝对时间，写入 CSV 用
        $tWave = $tAbs - $waveStart                  # 相对正弦起点，算波形用
        $desired = [int][math]::Round($MinW + $amp * (1 - [math]::Cos(2 * [math]::PI * $tWave / $PeriodSec)))
        if ($desired -ne $cmdW) {
            $cmdW = $desired
            $s = SetW $cmdW 'sine'
        } else {
            $s = Exchange 0x41 'sine'
        }
        if ($null -eq $s) { $reason = 'no_response'; break }
        Sample 'sine' $tAbs $cmdW $s
        $peakRef = [math]::Max($peakRef, $s.ReflectedW)
        $peakFwd = [math]::Max($peakFwd, $s.ForwardW)
        if (-not $s.RFOn -or $s.Fault -ne 0) { $reason = 'device_state_changed'; break }
        if ($s.ReflectedW -ge $HardRefLimit) { $reason = ('hard_reflection ref=' + $s.ReflectedW + 'W fwd=' + $s.ForwardW + 'W'); break }
        if ($s.ReflectedW -ge $SineRefLimit) { $badRef++ } else { $badRef = 0 }
        if ($badRef -ge 3) { $reason = ('sine_reflection ref=' + $s.ReflectedW + 'W fwd=' + $s.ForwardW + 'W'); break }
        $script:pwrTick = ([int]$script:pwrTick + 1)
        if ($script:pwrTick % 25 -eq 0) { Assert-Power ("sine t=" + [math]::Round($tWave,0)) }
        if ($tAbs - $lastSay -ge 5) {
            Say ("  t=" + [math]::Round($tAbs,1) + "s cmd=" + $cmdW + "W fwd=" + $s.ForwardW + " ref=" + $s.ReflectedW + " T=" + $s.T + " L=" + $s.L)
            $lastSay = $tAbs
        }
    }
    if (-not $reason) { $reason = 'wave_completed' }
    Say ("正弦结束: " + $reason + "  峰值正向 " + $peakFwd + "W  峰值反射 " + $peakRef + "W")
}
catch {
    if (-not $reason) { $reason = $_.Exception.Message }
    Say ('ERROR: ' + $_.Exception.Message)
}
finally {
    Say '=== 收尾：关射频并确认 ==='
    try {
        $attempts = 0
        while ($link.IsOpen -and $attempts -lt 3 -and $null -eq $confirmedOff) {
            $attempts++
            $null = Exchange 0x44 'disable'
            $offN = 0
            for ($j = 0; $j -lt 6; $j++) {
                $chk = Exchange 0x41 'after'
                if ($null -eq $chk -or $chk.RFOn) { Say '  RF 未确认关闭'; break }
                if ($chk.ForwardW -ne 0 -or $chk.ReflectedW -ne 0) { $offN = 0; continue }
                $offN++
                if ($offN -eq 3) { $confirmedOff = $chk; break }
            }
        }
        if ($null -ne $confirmedOff) {
            Say ("  OK 已确认关闭: RFOn=" + $confirmedOff.RFOn + " Fwd=" + $confirmedOff.ForwardW + " Ref=" + $confirmedOff.ReflectedW + " T=" + $confirmedOff.T + " L=" + $confirmedOff.L + " Auto=" + $confirmedOff.Auto)
        } else { Say '  !! RF 关闭未确认，请立即现场核实' }
        if ($null -ne $confirmedOff -and $confirmedOff.SetW -ne 20) {
            $null = SetW 20 'restore_20w'
            Say '  设定值回 20 W'
        }
        if ($null -ne $confirmedOff -and -not $confirmedOff.Auto) {
            $am = Exchange 0x4C 'restore_auto' @(0)
            if ($null -ne $am -and $am.Auto) { Say '  已恢复自动匹配' } else { Say '  !! 恢复自动未确认' }
        }
    } catch { Say ('  收尾异常: ' + $_.Exception.Message) }
    OpsLog "[CLOSE] 关闭串口"
    try { $link.Close() } catch {}
    try { $link.Dispose() } catch {}
    if ($rows.Count -gt 0 -and -not $script:csvHeaderWritten) {
        $rows | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8
        Say ('数据: ' + $OutputPath + ' (' + $rows.Count + ' 点)')
    }
    $logPath = [IO.Path]::ChangeExtension($OutputPath, '.log.txt')
    Set-Content -LiteralPath $logPath -Value ($log -join "`r`n") -Encoding UTF8
    Write-Host ''
    # 写结构化结果，供批处理读取
    try {
        $res = [pscustomobject]@{
            outcome = $reason
            rf_off_verified = ($null -ne $confirmedOff)
            ignited = $ignited
            retuned = $retuned
            peak_reflected_w = $peakRef
            peak_forward_w = $peakFwd
            samples = $rows.Count
        }
        $res | ConvertTo-Json | Set-Content -LiteralPath ($OutputPath + '.result.json') -Encoding UTF8
    } catch {}
    Write-Host ('结果 = ' + $reason)
    Write-Host ('反射检测到起辉 = ' + $ignited + '   (反射为 False 不代表未点火，须目视确认辉光)')
    Write-Host ('匹配重找收敛 = ' + $retuned)
    Write-Host ('射频关闭确认 = ' + ($null -ne $confirmedOff))
}
