# Probe the far-end text command protocol with harmless query commands only.
param(
    [string]$PortName = 'COM8',
    [int]$Baud = 19200,
    [int]$WindowMs = 1500
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 100
$sp.WriteTimeout = 1000
$sp.DtrEnable = $true
$sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

function Ask([string]$text, [string]$desc) {
    $payload = [System.Text.Encoding]::ASCII.GetBytes($text)
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write($payload, 0, $payload.Length)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $lastAt = 0
    while ($sw.ElapsedMilliseconds -lt $WindowMs) {
        $buf = New-Object 'System.Byte[]' 128
        $n = 0
        try { $n = $sp.Read($buf, 0, 128) } catch { $n = 0 }
        if ($n -gt 0) {
            for ($i = 0; $i -lt $n; $i++) { $acc.Add($buf[$i]) }
            $lastAt = $sw.ElapsedMilliseconds
        } else {
            if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $lastAt) -gt 250) { break }
            Start-Sleep -Milliseconds 10
        }
    }
    $rxHex = if ($acc.Count) { (($acc) | ForEach-Object { $_.ToString('X2') }) -join ' ' } else { '(none)' }
    $rxTxt = if ($acc.Count) { -join ($acc | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } }) } else { '' }
    Write-Host ("  " + $desc.PadRight(22) + " TX=" + $text.Replace("`r","\r").Replace("`n","\n").PadRight(26) + " RX=[" + $rxTxt + "]")
}

Write-Host ("=== text command probe on " + $PortName + " " + $Baud + " 8N1 ===")
Write-Host ''

# harmless query commands only -- no writes, no config changes
Ask "AT`r`n"            'AT'
Ask "AT`r"              'AT (CR only)'
Ask "ATI`r`n"           'ATI'
Ask "VER`r`n"           'VER'
Ask "?`r`n"             '?'
Ask "HELP`r`n"          'HELP'
Ask "INFO`r`n"          'INFO'
Ask "STATUS`r`n"        'STATUS'
Ask "READ`r`n"          'READ'
Ask "VER?`r`n"          'VER?'
Ask "AT+VER`r`n"        'AT+VER'
Ask "AT+VER?`r`n"       'AT+VER?'
Ask "AT+INFO`r`n"       'AT+INFO'
Ask "AT+ID?`r`n"        'AT+ID?'
Ask "AT+HELP?`r`n"      'AT+HELP?'
Ask "ERROR`r`n"         'ERROR'

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
