$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function DrainP($sp, [int]$ms, [int]$quiet = 350) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $last = 0
    while ($sw.ElapsedMilliseconds -lt $ms) {
        $buf = New-Object 'System.Byte[]' 256
        $c = 0
        try { $c = $sp.Read($buf, 0, 256) } catch { $c = 0 }
        if ($c -gt 0) { for ($i=0; $i -lt $c; $i++) { $acc.Add($buf[$i]) }; $last = $sw.ElapsedMilliseconds }
        else { if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt $quiet) { break }; Start-Sleep -Milliseconds 8 }
    }
    return ,$acc.ToArray()
}
function Asc([byte[]]$b) { return (-join ($b | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })) }

$combos = @(
    @{ b = 19200; p = 'Odd';  s = 'Two' },
    @{ b = 19200; p = 'Even'; s = 'Two' },
    @{ b = 19200; p = 'Even'; s = 'One' },
    @{ b = 19200; p = 'None'; s = 'One' }
)

$good = $null
foreach ($c in $combos) {
    $par = switch ($c.p) {
        'Even' { [System.IO.Ports.Parity]::Even }
        'Odd'  { [System.IO.Ports.Parity]::Odd }
        default { [System.IO.Ports.Parity]::None }
    }
    $stp = switch ($c.s) {
        'Two' { [System.IO.Ports.StopBits]::Two }
        default { [System.IO.Ports.StopBits]::One }
    }
    $sfx = '1'
    if ($c.s -eq 'Two') { $sfx = '2' }
    $label = "$($c.b) 8$($c.p.Substring(0,1))$sfx"

    try {
        $sp = New-Object System.IO.Ports.SerialPort('COM8', $c.b, $par, 8, $stp)
        $sp.ReadTimeout = 600
        $sp.WriteTimeout = 800
        $sp.DtrEnable = $true
        $sp.RtsEnable = $true
        $sp.Open()
    } catch { Write-Host ("--- " + $label + " 打开失败"); continue }

    Start-Sleep -Milliseconds 1200
    [void](DrainP $sp 500 200)
    $e = [System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    $sp.Write($e, 0, $e.Length)
    Start-Sleep -Milliseconds 1500
    $r = Asc (DrainP $sp 1400)

    $rShow = '(无)'
    if ($r.Length -gt 0) { $rShow = $r.Substring(0, [Math]::Min(36, $r.Length)) }
    Write-Host ("--- " + $label + " : +++ -> " + $rShow)

    if ($r -match 'OK') {
        # 读参数
        $cfg = [ordered]@{}
        foreach ($q in @('AT+VER?', 'AT+ADDR?', 'AT+FREQ?', 'AT+SYMBOL?', 'AT+PWR?', 'AT+UART?')) {
            try { $sp.DiscardInBuffer() } catch {}
            $b2 = [System.Text.Encoding]::ASCII.GetBytes($q + "`r`n")
            $sp.Write($b2, 0, $b2.Length)
            Start-Sleep -Milliseconds 700
            $vv = Asc (DrainP $sp 1500)
            $show = '(无)'
            if ($vv.Length -gt 0) { $show = $vv.Substring(0, [Math]::Min(64, $vv.Length)) }
            Write-Host ("      " + $q.PadRight(12) + " -> " + $show)
            $cfg[$q] = $vv
        }
        $x2 = [System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
        $sp.Write($x2, 0, $x2.Length)
        Start-Sleep -Milliseconds 900
        $good = $label
        try { $sp.Close() } catch {}
        $sp.Dispose()
        break
    }
    try { $sp.Close() } catch {}
    $sp.Dispose()
    Start-Sleep -Milliseconds 300
}

Write-Host ''
if ($null -ne $good) {
    Write-Host ('正确串口组合: ' + $good)
} else {
    Write-Host '所有组合都没能进入配置模式'
}
