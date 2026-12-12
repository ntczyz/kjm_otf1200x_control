# Loopback test: both modules are on this PC.
#   COM8 module UART = 19200 8N1  (check:None)
#   COM9 module UART = 19200 8E1  (check:Even)
# Send a pattern from one side and read it on the other. Proves the radio link.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function NewPort([string]$name, [int]$baud, [string]$parity) {
    $p = switch ($parity) {
        'Even' { [System.IO.Ports.Parity]::Even }
        'Odd'  { [System.IO.Ports.Parity]::Odd }
        default { [System.IO.Ports.Parity]::None }
    }
    $sp = New-Object System.IO.Ports.SerialPort($name, $baud, $p, 8, [System.IO.Ports.StopBits]::One)
    $sp.ReadTimeout = 100
    $sp.WriteTimeout = 1000
    $sp.DtrEnable = $true
    $sp.RtsEnable = $true
    return $sp
}
function DrainPort($sp, [int]$ms){
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $acc=New-Object System.Collections.Generic.List[byte]
    $last=0
    while($sw.ElapsedMilliseconds -lt $ms){
        $buf=New-Object 'System.Byte[]' 256
        $n=0
        try{ $n=$sp.Read($buf,0,256) }catch{ $n=0 }
        if($n -gt 0){ for($i=0;$i -lt $n;$i++){ $acc.Add($buf[$i]) }; $last=$sw.ElapsedMilliseconds }
        else { if($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 400){ break }; Start-Sleep -Milliseconds 10 }
    }
    return ,$acc.ToArray()
}
function Hexs([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }

$portA = 'COM8'; $parA = 'None'
$portB = 'COM9'; $parB = 'Even'

Write-Host ("=== loopback: " + $portA + "(8N1) <-> " + $portB + "(8E1) ===")
$a = NewPort $portA 19200 $parA
$b = NewPort $portB 19200 $parB
try { $a.Open() } catch { Write-Host ("  " + $portA + " open fail: " + $_.Exception.Message); exit 1 }
try { $b.Open() } catch { Write-Host ("  " + $portB + " open fail: " + $_.Exception.Message); $a.Close(); exit 1 }
Write-Host '  both ports open'

$pattern = [byte[]](0x01,0x03,0x00,0x00,0x00,0x01,0x84,0x0A)
$ok = 0

Write-Host ''
Write-Host ("--- direction A -> B (" + $portA + " send, " + $portB + " receive) ---")
for ($i = 0; $i -lt 3; $i++) {
    try { $b.DiscardInBuffer() } catch {}
    $a.Write($pattern, 0, $pattern.Length)
    $rx = DrainPort $b 2500
    $tag = if ($rx.Length) { (Hexs $rx) } else { '(nothing)' }
    Write-Host ("  try " + ($i+1) + ": TX=" + (Hexs $pattern) + "  RX=" + $tag)
    if ($rx.Length -ge $pattern.Length) { $ok++ }
    Start-Sleep -Milliseconds 400
}

Write-Host ''
Write-Host ("--- direction B -> A (" + $portB + " send, " + $portA + " receive) ---")
for ($i = 0; $i -lt 3; $i++) {
    try { $a.DiscardInBuffer() } catch {}
    $b.Write($pattern, 0, $pattern.Length)
    $rx = DrainPort $a 2500
    $tag = if ($rx.Length) { (Hexs $rx) } else { '(nothing)' }
    Write-Host ("  try " + ($i+1) + ": TX=" + (Hexs $pattern) + "  RX=" + $tag)
    if ($rx.Length -ge $pattern.Length) { $ok++ }
    Start-Sleep -Milliseconds 400
}

try { $a.Close() } catch {}
try { $b.Close() } catch {}
$a.Dispose(); $b.Dispose()
Write-Host ''
if ($ok -ge 4) { Write-Host 'RADIO LINK IS GOOD BOTH WAYS' -ForegroundColor Green }
elseif ($ok -gt 0) { Write-Host 'PARTIAL / ONE-WAY LINK' -ForegroundColor Yellow }
else { Write-Host 'NO BYTES CROSSED THE RADIO' -ForegroundColor Red }
Write-Host 'done'
