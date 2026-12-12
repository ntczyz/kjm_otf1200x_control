# Discover the AT command parameter set of the DTECH TP5606 (query-only, no writes).
param(
    [string]$PortName = 'COM8',
    [int]$Baud = 19200,
    [int]$WindowMs = 1200
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 100
$sp.WriteTimeout = 1000
$sp.DtrEnable = $true
$sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

function Ask([string]$cmd) {
    $payload = [System.Text.Encoding]::ASCII.GetBytes($cmd)
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write($payload, 0, $payload.Length)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $lastAt = 0
    while ($sw.ElapsedMilliseconds -lt $WindowMs) {
        $buf = New-Object 'System.Byte[]' 256
        $n = 0
        try { $n = $sp.Read($buf, 0, 256) } catch { $n = 0 }
        if ($n -gt 0) {
            for ($i = 0; $i -lt $n; $i++) { $acc.Add($buf[$i]) }
            $lastAt = $sw.ElapsedMilliseconds
        } else {
            if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $lastAt) -gt 250) { break }
            Start-Sleep -Milliseconds 10
        }
    }
    $txt = -join ($acc | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })
    return $txt
}

$params = @('BAUD','BAUDRATE','PORT','ADDR','ADDRESS','FREQ','FREQUENCY','CHAN','CHANNEL',
            'RATE','BPS','SPEED','MODE','WORK','NET','DATA','TRANS','TYPE','ROLE','POWER',
            'NETID','NODE','ID','PWR','PARITY','STOP','AIR','LINK','CFG','SYS','VER','STATE')

Write-Host ("=== AT+<PARAM>? discovery on " + $PortName + " " + $Baud + " 8N1 ===")
Write-Host ''

foreach ($p in $params) {
    $cmd = "AT+" + $p + "?`r`n"
    $r = Ask $cmd
    if ($r) {
        Write-Host ("  AT+" + $p.PadRight(12) + "?  ->  " + $r)
    }
    Start-Sleep -Milliseconds 80
}

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
