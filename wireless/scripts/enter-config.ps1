# Enter CONFIG mode from DATA mode using the classic +++ escape with proper guard timing.
param([string]$PortName = 'COM8', [int]$Baud = 19200)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 100
$sp.WriteTimeout = 1000
$sp.DtrEnable = $true
$sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

function Drain([int]$ms) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    while ($sw.ElapsedMilliseconds -lt $ms) {
        $buf = New-Object 'System.Byte[]' 256
        $n = 0
        try { $n = $sp.Read($buf, 0, 256) } catch { $n = 0 }
        if ($n -gt 0) { for ($i=0; $i -lt $n; $i++) { $acc.Add($buf[$i]) } }
        else { Start-Sleep -Milliseconds 20 }
    }
    return ,$acc.ToArray()
}
function Ascii([byte[]]$b) { return (-join ($b | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })) }

function TryEscape([string]$label, [byte[]]$esc, [int]$guardBefore, [int]$guardAfter) {
    Start-Sleep -Milliseconds $guardBefore
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write($esc, 0, $esc.Length)
    Start-Sleep -Milliseconds $guardAfter
    $rx = Drain 900
    $txt = if ($rx.Length) { Ascii $rx } else { '(none)' }
    Write-Host ("  " + $label.PadRight(34) + " -> " + $txt)
    if ($rx.Length -gt 0) { Write-Host ("      hex: " + ((($rx) | ForEach-Object { $_.ToString('X2') }) -join ' ')) }
    return $rx
}

Write-Host '=== trying to enter CONFIG mode from DATA mode ==='
Write-Host ''
Write-Host ("port " + $PortName + " open @ " + $Baud + " 8N1")
Write-Host ''

$plus = [System.Text.Encoding]::ASCII.GetBytes('+++')
$plusCrLf = [System.Text.Encoding]::ASCII.GetBytes("+++`r`n")

# classic: 1.2s idle, +++, 1.2s idle
TryEscape '+++ (guard 1200/1200)'        $plus   1200 1200
Start-Sleep -Milliseconds 300
# then ask AT
Start-Sleep -Milliseconds 800
try { $sp.DiscardInBuffer() } catch {}
$at = [System.Text.Encoding]::ASCII.GetBytes("AT`r`n")
$sp.Write($at, 0, $at.Length)
Start-Sleep -Milliseconds 800
$rx = Drain 900
Write-Host ("  AT after +++                       -> " + $(if ($rx.Length) { Ascii $rx } else { '(none)' }))

# try longer guards
TryEscape '+++ (guard 2000/2000)'        $plus   2000 2000
TryEscape '+++ (guard 500/500)'          $plus   500 500
TryEscape '+++ CRLF (guard 1200/1200)'   $plusCrLf 1200 1200
TryEscape 'aaa (common alt escape)'      ([System.Text.Encoding]::ASCII.GetBytes('aaa')) 1200 1200
TryEscape 'AT+MODE=1 (as data)'          ([System.Text.Encoding]::ASCII.GetBytes("AT+MODE=1`r`n")) 1200 1200
TryEscape 'AT+ATCMD=+++ (as data)'       ([System.Text.Encoding]::ASCII.GetBytes("AT+ATCMD=+++`r`n")) 1200 1200

Write-Host ''
Write-Host '=== final AT check ==='
Start-Sleep -Milliseconds 1000
try { $sp.DiscardInBuffer() } catch {}
$sp.Write($at, 0, $at.Length)
Start-Sleep -Milliseconds 900
$rx = Drain 1200
Write-Host ("  AT  -> " + $(if ($rx.Length) { Ascii $rx } else { '(none)' }))
try { $sp.DiscardInBuffer() } catch {}
$ver = [System.Text.Encoding]::ASCII.GetBytes("AT+VER?`r`n")
$sp.Write($ver, 0, $ver.Length)
Start-Sleep -Milliseconds 900
$rx2 = Drain 1500
Write-Host ("  AT+VER?  -> " + $(if ($rx2.Length) { Ascii $rx2 } else { '(none)' }))

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
