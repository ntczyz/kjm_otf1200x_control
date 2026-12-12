# ============================================================
#  升温测试：19.3 °C -> 100 °C @ 10 °C/min，保温 10 分钟，然后停止并还原
#  无线链路：COM8 @ 19200 8N1 -> TPUNB -> 炉子 (AIBUS addr=1, 19200 8E1)
#
#  安全设计：
#    - 输出限幅 OPH 保持 60%（不动）
#    - 上限报警 HIAL 保持 1250 °C（不动）
#    - 升温速率 SPr = 100 (10 °C/min) 由控制器自己限速
#    - 无论脚本正常结束还是出错，finally 里都会执行【停止 + 还原】
# ============================================================
param(
    [int]$TargetC = 100,        # 目标温度 °C
    [int]$RampCPerMin = 10,     # 升温速率 °C/min
    [int]$HoldMinutes = 10,     # 保温时间
    [string]$PortName = 'COM8',
    [int]$Baud = 19200,
    [int]$Addr = 1,
    [string]$CsvPath = ''
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not $CsvPath) {
    $CsvPath = 'C:\Users\endmin\Documents\Deepseek\scripts\heat-test-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv'
}

# ---------- serial ----------
$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 300
$sp.WriteTimeout = 1000
$sp.DtrEnable = $true
$sp.RtsEnable = $true

function DrainPort([int]$ms, [int]$quiet = 450) {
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
function S16([int]$v) { if ($v -gt 32767) { return ($v - 65536) }; return $v }

function ReadParam([int]$code) {
    $cs = ($code * 256 + 0x52 + $Addr) -band 0xFFFF
    $f = [byte[]]([byte](0x80+$Addr),[byte](0x80+$Addr),[byte]0x52,[byte]$code,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
    for ($t = 1; $t -le 3; $t++) {
        try { $sp.DiscardInBuffer() } catch {}
        $sp.Write($f, 0, $f.Length)
        $rx = DrainPort 3000 450
        if ($rx.Length -ge 10) {
            $pv = [int]$rx[0] + 256*[int]$rx[1]
            $sv = [int]$rx[2] + 256*[int]$rx[3]
            $mv = [int]$rx[4]; $st = [int]$rx[5]
            $dat = [int]$rx[6] + 256*[int]$rx[7]
            $crc = [int]$rx[8] + 256*[int]$rx[9]
            if ((($pv + $sv + $mv + $st*256 + $dat + $Addr) -band 0xFFFF) -eq $crc) {
                return [pscustomobject]@{ PV=$pv; SV=$sv; MV=$mv; ST=$st; DATA=(S16 $dat); RAW=$dat }
            }
        }
        Start-Sleep -Milliseconds 120
    }
    return $null
}

function WriteParam([int]$code, [int]$value) {
    $v = if ($value -lt 0) { $value + 65536 } else { $value }
    $cs = ($code * 256 + 0x43 + $Addr + $v) -band 0xFFFF
    $f = [byte[]]([byte](0x80+$Addr),[byte](0x80+$Addr),[byte]0x43,[byte]$code,[byte]($v -band 0xFF),[byte](($v -shr 8) -band 0xFF),[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
    for ($t = 1; $t -le 3; $t++) {
        try { $sp.DiscardInBuffer() } catch {}
        $sp.Write($f, 0, $f.Length)
        $rx = DrainPort 3000 450
        if ($rx.Length -ge 10) {
            $crc = [int]$rx[8] + 256*[int]$rx[9]
            $calc = (([int]$rx[0]+256*[int]$rx[1]) + ([int]$rx[2]+256*[int]$rx[3]) + [int]$rx[4] + [int]$rx[5]*256 + ([int]$rx[6]+256*[int]$rx[7]) + $Addr) -band 0xFFFF
            if ($calc -eq $crc) { return $true }
        }
        Start-Sleep -Milliseconds 120
    }
    return $false
}

# ---------- state ----------
$log = New-Object System.Collections.Generic.List[string]
function Say([string]$m) {
    $line = (Get-Date -Format 'HH:mm:ss') + '  ' + $m
    Write-Host $line
    $log.Add($line)
}

$orig = $null
$started = $false

try {
    $sp.Open()
    Say ("port " + $PortName + " opened")

    # ---- read & back up ----
    $d = ReadParam 0x00
    if (-not $d) { throw 'cannot read PV - link down' }
    Say ("current: PV=" + $d.PV + " (" + [math]::Round($d.PV/10.0,1) + " C) SV=" + $d.SV + " MV=" + $d.MV + " ST=0x" + $d.ST.ToString('X2'))

    $orig = [pscustomobject]@{
        SV   = (ReadParam 0x00).DATA
        Pno  = (ReadParam 0x2B).DATA
        SPr  = (ReadParam 0x2A).DATA
        Srun = (ReadParam 0x1B).DATA
        AMAn = (ReadParam 0x18).DATA
    }
    Say ("backup: SV=" + $orig.SV + " Pno=" + $orig.Pno + " SPr=" + $orig.SPr + " Srun=" + $orig.Srun + " AMAn=" + $orig.AMAn)

    $backupPath = [System.IO.Path]::ChangeExtension($CsvPath, '.backup.json')
    $orig | ConvertTo-Json | Set-Content -Path $backupPath -Encoding UTF8
    Say ("backup saved: " + $backupPath)

    # ---- configure ----
    $svRaw = [int]($TargetC * 10)
    $sprRaw = [int]($RampCPerMin * 10)

    Say ("write Pno=0 (disable program) -> " + (WriteParam 0x2B 0))
    Say ("write SPr=" + $sprRaw + " (" + $RampCPerMin + " C/min) -> " + (WriteParam 0x2A $sprRaw))
    Say ("write SV=" + $svRaw + " (" + $TargetC + " C) -> " + (WriteParam 0x00 $svRaw))
    Start-Sleep -Milliseconds 300
    $chk = ReadParam 0x00
    Say ("verify SV=" + $chk.SV + " (target raw " + $svRaw + ")")

    # ---- start ----
    Say ('write Srun=0 (START) -> ' + (WriteParam 0x1B 0))
    $started = $true
    Start-Sleep -Milliseconds 500

    # ---- CSV ----
    $csvHeader = 'time,elapsed_s,PV_raw,PV_C,SV_raw,SV_C,MV,ST'
    Set-Content -Path $CsvPath -Value $csvHeader -Encoding UTF8

    $t0 = Get-Date
    $deadline = $t0.AddMinutes(40)   # hard cap
    $lastSay = $t0.AddSeconds(-10)

    Say ("STARTED ramp to " + $TargetC + " C at " + $RampCPerMin + " C/min, hold " + $HoldMinutes + " min")

    # ---- ramp phase ----
    $reached = $false
    $failCount = 0
    $MaxFail = 6
    while ((Get-Date) -lt $deadline) {
        $d = ReadParam 0x00
        if (-not $d) {
            $failCount++
            Say ("WARN link loss " + $failCount + "/" + $MaxFail + " (no valid frame)")
            if ($failCount -ge $MaxFail) {
                throw ('LINK LOST after ' + $failCount + ' consecutive read failures - stopping for safety')
            }
            Start-Sleep -Seconds 2
            continue
        }
        if ($failCount -gt 0) { Say ("link recovered after " + $failCount + " failure(s)") }
        $failCount = 0
        if ($d) {
            $pvC = [math]::Round($d.PV/10.0,1)
            $svC = [math]::Round($d.SV/10.0,1)
            $el = [math]::Round(((Get-Date) - $t0).TotalSeconds,0)
            Add-Content -Path $CsvPath -Value ((Get-Date -Format 'HH:mm:ss') + ',' + $el + ',' + $d.PV + ',' + $pvC + ',' + $d.SV + ',' + $svC + ',' + $d.MV + ',0x' + $d.ST.ToString('X2')) -Encoding UTF8
            if (((Get-Date) - $lastSay).TotalSeconds -ge 20) {
                Say ("ramp  PV=" + $pvC + " C  target=" + $svC + " C  MV=" + $d.MV + "%  elapsed=" + $el + "s")
                $lastSay = Get-Date
            }
            if ($pvC -ge ($TargetC - 1.0)) { $reached = $true; break }
        }
        Start-Sleep -Seconds 3
    }
    if ($reached) { Say ("reached " + $TargetC + " C (within 1 C)") } else { Say 'ramp timed out or link issues' }

    # ---- hold phase ----
    $holdEnd = (Get-Date).AddMinutes($HoldMinutes)
    Say ("holding " + $HoldMinutes + " min")
    $failCount = 0
    while ((Get-Date) -lt $holdEnd -and (Get-Date) -lt $deadline) {
        $d = ReadParam 0x00
        if (-not $d) {
            $failCount++
            Say ("WARN link loss " + $failCount + "/" + $MaxFail + " (no valid frame)")
            if ($failCount -ge $MaxFail) {
                throw ('LINK LOST after ' + $failCount + ' consecutive read failures - stopping for safety')
            }
            Start-Sleep -Seconds 2
            continue
        }
        if ($failCount -gt 0) { Say ("link recovered after " + $failCount + " failure(s)") }
        $failCount = 0
        if ($d) {
            $pvC = [math]::Round($d.PV/10.0,1)
            $svC = [math]::Round($d.SV/10.0,1)
            $el = [math]::Round(((Get-Date) - $t0).TotalSeconds,0)
            Add-Content -Path $CsvPath -Value ((Get-Date -Format 'HH:mm:ss') + ',' + $el + ',' + $d.PV + ',' + $pvC + ',' + $d.SV + ',' + $svC + ',' + $d.MV + ',0x' + $d.ST.ToString('X2')) -Encoding UTF8
            if (((Get-Date) - $lastSay).TotalSeconds -ge 20) {
                $remain = [math]::Round(($holdEnd - (Get-Date)).TotalSeconds,0)
                Say ("hold  PV=" + $pvC + " C  SV=" + $svC + " C  MV=" + $d.MV + "%  remain=" + $remain + "s")
                $lastSay = Get-Date
            }
        }
        Start-Sleep -Seconds 3
    }
    Say 'hold finished'
}
catch {
    Say ("ERROR: " + $_.Exception.Message)
}
finally {
    # ---- always stop and restore ----
    Say '=== stopping heater and restoring parameters ==='
    try {
        if ($started) {
            Say ('Srun=1 (STOP) -> ' + (WriteParam 0x1B 1))
            Start-Sleep -Milliseconds 300
            Say ('SV=0 -> ' + (WriteParam 0x00 0))
        }
        if ($orig) {
            Say ('restore SPr=' + $orig.SPr + ' -> ' + (WriteParam 0x2A $orig.SPr))
            Say ('restore Pno=' + $orig.Pno + ' -> ' + (WriteParam 0x2B $orig.Pno))
            Say ('restore AMAn=' + $orig.AMAn + ' -> ' + (WriteParam 0x18 $orig.AMAn))
        }
        $d = ReadParam 0x00
        if ($d) {
            Say ("final: PV=" + [math]::Round($d.PV/10.0,1) + " C  SV=" + $d.SV + "  MV=" + $d.MV + "  ST=0x" + $d.ST.ToString('X2'))
        }
        Say ('Srun now = ' + (ReadParam 0x1B).DATA + '  (1 = stopped)')
        Say ('SPr now  = ' + (ReadParam 0x2A).DATA)
        Say ('Pno now  = ' + (ReadParam 0x2B).DATA)
    }
    catch {
        Say ('RESTORE ERROR: ' + $_.Exception.Message)
    }
    try { $sp.Close() } catch {}
    try { $sp.Dispose() } catch {}
    $logPath = [System.IO.Path]::ChangeExtension($CsvPath, '.log.txt')
    Set-Content -Path $logPath -Value ($log -join "`r`n") -Encoding UTF8
    Write-Host ''
    Write-Host ('CSV : ' + $CsvPath)
    Write-Host ('LOG : ' + $logPath)
    Write-Host 'DONE'
}
