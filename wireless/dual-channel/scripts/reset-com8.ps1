# 退出 COM8 模块的配置模式，并读取其参数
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
    @{ b = 19200; p = 'None'; s = 'Two' },
    @{ b = 19200; p = 'Even'; s = 'One' },
    @{ b = 19200; p = 'Odd';  s = 'One' }
)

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
    $sfx = if ($c.s -eq 'Two') { '2' } else { '1' }
    $label = "$($c.b) 8$($c.p.Substring(0,1))$sfx"

    try {
        $sp = New-Object System.IO.Ports.SerialPort('COM8', $c.b, $par, 8, $stp)
        $sp.ReadTimeout = 500
        $sp.WriteTimeout = 800
        $sp.DtrEnable = $true
        $sp.RtsEnable = $true
        $sp.Open()
    } catch { continue }

    Start-Sleep -Milliseconds 800
    [void](DrainP $sp 600 200)

    # 连发 AT+EXIT=1 三次
    for ($k = 1; $k -le 3; $k++) {
        $x = [System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
        $sp.Write($x, 0, $x.Length)
        Start-Sleep -Milliseconds 600
        [void](DrainP $sp 500 200)
    }
    Start-Sleep -Milliseconds 900

    $after = Asc (DrainP $sp 1500 300)
    $hasErr = ($after -match 'ERROR')
    $state = if ($after.Length -eq 0) { '完全静默' } elseif ($hasErr) { '仍在报错' } else { '静默' }
    Write-Host ("--- " + $label + " : 退出后 " + $state)
    if ($after.Length -gt 0) { Write-Host ("    残留: " + $after.Substring(0, [Math]::Min(50, $after.Length))) }

    if (-not $hasErr) {
        Write-Host '    => 这个组合正确'
        Write-Host ''
        Write-Host '    重新进配置模式读参数:'
        Start-Sleep -Milliseconds 500
        $e = [System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
        try { $sp.DiscardInBuffer() } catch {}
        $sp.Write($e, 0, $e.Length)
        Start-Sleep -Milliseconds 1500
        $r = Asc (DrainP $sp 1400)
        Write-Host ("      +++ -> " + (if ($r.Length -gt 0) { $r.Substring(0, [Math]::Min(30, $r.Length)) } else { '(无)' }))
        if ($r -match 'OK') {
            foreach ($q in @('AT+VER?', 'AT+ADDR?', 'AT+FREQ?', 'AT+SYMBOL?', 'AT+UART?')) {
                try { $sp.DiscardInBuffer() } catch {}
                $b2 = [System.Text.Encoding]::ASCII.GetBytes($q + "`r`n")
                $sp.Write($b2, 0, $b2.Length)
                Start-Sleep -Milliseconds 700
                $vv = Asc (DrainP $sp 1500)
                Write-Host ("      " + $q.PadRight(12) + " -> " + (if ($vv.Length -gt 0) { $vv.Substring(0, [Math]::Min(60, $vv.Length)) } else { '(无)' }))
            }
            $x2 = [System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
            $sp.Write($x2, 0, $x2.Length)
            Start-Sleep -Milliseconds 900
        }
        try { $sp.Close() } catch {}
        $sp.Dispose()
        break
    }

    try { $sp.Close() } catch {}
    $sp.Dispose()
    Start-Sleep -Milliseconds 300
}
Write-Host 'done'
