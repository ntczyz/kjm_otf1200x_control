# ============================================================
#  降温监控（纯只读，不写任何参数）
#  每 3 秒读一次 PV/SV/MV，记录到 CSV，直到温度降到 -StopBelowC 以下或超时
# ============================================================
param(
    [int]$StopBelowC = 40,
    [int]$MaxMinutes = 90,
    [string]$PortName = 'COM8',
    [int]$Baud = 19200,
    [int]$Addr = 1,
    [string]$CsvPath = ''
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not $CsvPath) {
    $CsvPath = 'C:\Users\endmin\Documents\Deepseek\scripts\heat-test-cooling-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv'
}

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
                return [pscustomobject]@{ PV=$pv; SV=$sv; MV=$mv; ST=$st; DATA=(S16 $dat) }
            }
        }
        Start-Sleep -Milliseconds 120
    }
    return $null
}

$log = New-Object System.Collections.Generic.List[string]
function Say([string]$m) {
    $line = (Get-Date -Format 'HH:mm:ss') + '  ' + $m
    Write-Host $line
    $log.Add($line)
}

try {
    $sp.Open()
    Say ("cooling monitor started  port=" + $PortName + "  csv=" + $CsvPath)

    $d0 = ReadParam 0x00
    if (-not $d0) { throw 'cannot read PV' }
    $startC = [math]::Round($d0.PV/10.0, 1)
    Say ("starting PV=" + $startC + " C   will stop below " + $StopBelowC + " C   max " + $MaxMinutes + " min")

    # read-only snapshot of the key parameters
    $snap = [ordered]@{}
    foreach ($k in @(
        @{c=0x01;n='HIAL'}, @{c=0x02;n='LoAL'}, @{c=0x06;n='CtrL'}, @{c=0x07;n='P'}, @{c=0x08;n='I'},
        @{c=0x09;n='d'}, @{c=0x0C;n='dPt'}, @{c=0x13;n='OPH'}, @{c=0x12;n='OPL'}, @{c=0x18;n='AMAn'},
        @{c=0x1B;n='Srun'}, @{c=0x2A;n='SPr'}, @{c=0x2B;n='Pno'}, @{c=0x2E;n='STEP'}, @{c=0x15;n='Model'}, @{c=0x16;n='Addr'}
    )) {
        $r = ReadParam $k.c
        if ($r) { $snap[$k.n] = $r.DATA }
        Start-Sleep -Milliseconds 60
    }
    Say ('parameters: ' + (($snap.GetEnumerator() | ForEach-Object { $_.Key + '=' + $_.Value }) -join '  '))
    $snapPath = [System.IO.Path]::ChangeExtension($CsvPath, '.params.json')
    $snap | ConvertTo-Json | Set-Content -Path $snapPath -Encoding UTF8
    Say ('snapshot saved: ' + $snapPath)

    Set-Content -Path $CsvPath -Value 'time,elapsed_s,PV_raw,PV_C,SV_raw,SV_C,MV,ST' -Encoding UTF8

    $t0 = Get-Date
    $deadline = $t0.AddMinutes($MaxMinutes)
    $lastSay = $t0.AddSeconds(-30)
    $fail = 0
    $stopReason = 'timeout'

    while ((Get-Date) -lt $deadline) {
        $d = ReadParam 0x00
        if (-not $d) {
            $fail++
            Say ("WARN link loss " + $fail + "/6")
            if ($fail -ge 6) { $stopReason = 'link lost'; break }
            Start-Sleep -Seconds 2
            continue
        }
        $fail = 0
        $pvC = [math]::Round($d.PV/10.0, 1)
        $svC = [math]::Round($d.SV/10.0, 1)
        $el = [math]::Round(((Get-Date) - $t0).TotalSeconds, 0)
        Add-Content -Path $CsvPath -Value ((Get-Date -Format 'HH:mm:ss') + ',' + $el + ',' + $d.PV + ',' + $pvC + ',' + $d.SV + ',' + $svC + ',' + $d.MV + ',0x' + $d.ST.ToString('X2')) -Encoding UTF8

        if (((Get-Date) - $lastSay).TotalSeconds -ge 30) {
            Say ("cool  PV=" + $pvC + " C  MV=" + $d.MV + "%  elapsed=" + [math]::Round($el/60.0,1) + " min")
            $lastSay = Get-Date
        }
        if ($pvC -le $StopBelowC) { $stopReason = 'reached ' + $StopBelowC + ' C'; break }
        Start-Sleep -Seconds 3
    }

    $dEnd = ReadParam 0x00
    $endC = if ($dEnd) { [math]::Round($dEnd.PV/10.0,1) } else { $null }
    Say ('cooling finished: ' + $stopReason + '   PV=' + $endC + ' C')
    Say ('total cooling time: ' + [math]::Round(((Get-Date) - $t0).TotalMinutes,1) + ' min')
}
catch {
    Say ('ERROR: ' + $_.Exception.Message)
}
finally {
    try { $sp.Close() } catch {}
    try { $sp.Dispose() } catch {}
    $logPath = [System.IO.Path]::ChangeExtension($CsvPath, '.log.txt')
    Set-Content -Path $logPath -Value ($log -join "`r`n") -Encoding UTF8
    Write-Host ''
    Write-Host ('CSV : ' + $CsvPath)
    Write-Host ('LOG : ' + $logPath)
    Write-Host 'DONE'
}
