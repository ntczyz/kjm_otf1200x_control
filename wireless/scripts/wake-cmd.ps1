# Can we reach the module's command parser while it is in data mode?
# NOTE: function name must not be R/Rd (collide with PowerShell aliases).
param([string]$PortName = 'COM8', [int]$Baud = 19200)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 100; $sp.WriteTimeout = 1000
$sp.DtrEnable = $true; $sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

function Send-AtText([string]$label, [string]$text, [int]$win = 2500) {
    $b = [System.Text.Encoding]::ASCII.GetBytes($text)
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write($b, 0, $b.Length)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $last = 0
    while ($sw.ElapsedMilliseconds -lt $win) {
        $buf = New-Object 'System.Byte[]' 256
        $n = 0
        try { $n = $sp.Read($buf, 0, 256) } catch { $n = 0 }
        if ($n -gt 0) {
            for ($i = 0; $i -lt $n; $i++) { $acc.Add($buf[$i]) }
            $last = $sw.ElapsedMilliseconds
        } else {
            if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 400) { break }
            Start-Sleep -Milliseconds 10
        }
    }
    $txt = -join ($acc | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })
    if (-not $txt) { $txt = '(none)' }
    Write-Host ("  " + $label.PadRight(30) + " -> " + $txt)
}

Write-Host '=== trying to wake the command parser in data mode ==='
Write-Host ''
Send-AtText 'plain AT'              "AT`r`n"
Send-AtText 'plain AT+VER?'         "AT+VER?`r`n"
Send-AtText 'AT+ATCMD=AT+VER?'      "AT+ATCMD=AT+VER?`r`n"
Send-AtText 'AT+ATCMD=AT+EXIT=1'    "AT+ATCMD=AT+EXIT=1`r`n"
Send-AtText '+++ (classic escape)'  '+++'
Start-Sleep -Milliseconds 500
Send-AtText 'AT after +++'          "AT`r`n"
Send-AtText 'AT+REBOOT'             "AT+REBOOT`r`n"
Start-Sleep -Seconds 3
Send-AtText 'AT+VER? after reboot'  "AT+VER?`r`n"

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
