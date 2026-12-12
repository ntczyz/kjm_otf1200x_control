# Look for the command that leaves AT-command mode / enters transparent mode.
# Query-only first; a few benign "mode" commands are included but no parameter writes.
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
    return (-join ($acc | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } }))
}

$tests = @(
  @('AT+?',        'command list?'),
  @('AT+HELP',     'help'),
  @('AT+EXIT?',    'exit?'),
  @('AT+ESC?',     'esc?'),
  @('AT+QUIT?',    'quit?'),
  @('AT+RUN?',     'run?'),
  @('AT+GO?',      'go?'),
  @('AT+OP?',      'op?'),
  @('AT+UART?',    'uart?'),
  @('AT+SERIAL?',  'serial?'),
  @('AT+RS485?',   'rs485?'),
  @('AT+BR?',      'br?'),
  @('AT+SPD?',     'spd?'),
  @('AT+GROUP?',   'group?'),
  @('AT+DEV?',     'dev?'),
  @('AT+MODEL?',   'model?'),
  @('AT+SN?',      'sn?'),
  @('AT+HW?',      'hw?'),
  @('AT+DATE?',    'date?'),
  @('AT+BAND?',    'band?'),
  @('AT+CH?',      'ch?'),
  @('AT+SYNC?',    'sync?'),
  @('AT+ACK?',     'ack?'),
  @('AT+DELAY?',   'delay?'),
  @('AT+TTL?',     'ttl?'),
  @('AT+RETRY?',   'retry?'),
  @('AT+ENC?',     'enc?'),
  @('AT+KEY?',     'key?'),
  @('AT+PANID?',   'panid?')
)

Write-Host ("=== mode / parameter discovery on " + $PortName + " " + $Baud + " 8N1 ===")
Write-Host ''
foreach ($t in $tests) {
    $cmd = $t[0] + "`r`n"
    $r = Ask $cmd
    $show = if ($r) { $r } else { '(no reply)' }
    Write-Host ("  " + $t[0].PadRight(14) + " -> " + $show)
    Start-Sleep -Milliseconds 90
}

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
