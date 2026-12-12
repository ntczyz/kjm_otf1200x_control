# Force BOTH modules to the same air rate (index 4 = 19.2 kbps) and same address (1),
# then prove the radio link with a loopback.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function NewPort([string]$name,[int]$baud){
    $sp = New-Object System.IO.Ports.SerialPort($name,$baud,[System.IO.Ports.Parity]::None,8,[System.IO.Ports.StopBits]::One)
    $sp.ReadTimeout=100; $sp.WriteTimeout=1000; $sp.DtrEnable=$true; $sp.RtsEnable=$true
    return $sp
}
function DrainPort($sp,[int]$ms){
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $acc=New-Object System.Collections.Generic.List[byte]
    $last=0
    while($sw.ElapsedMilliseconds -lt $ms){
        $buf=New-Object 'System.Byte[]' 256
        $n=0
        try{ $n=$sp.Read($buf,0,256) }catch{ $n=0 }
        if($n -gt 0){ for($i=0;$i -lt $n;$i++){ $acc.Add($buf[$i]) }; $last=$sw.ElapsedMilliseconds }
        else { if($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 350){ break }; Start-Sleep -Milliseconds 10 }
    }
    return ,$acc.ToArray()
}
function Asc([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function Hexs([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }

function SendAndRead($sp, [string]$cmd, [int]$wait = 1200) {
    try{ $sp.DiscardInBuffer() }catch{}
    $b=[System.Text.Encoding]::ASCII.GetBytes($cmd + "`r`n")
    $sp.Write($b,0,$b.Length)
    Start-Sleep -Milliseconds $wait
    return (Asc (DrainPort $sp 1600))
}

function ConfigureModule([string]$port, [int]$rateIndex, [int]$addr) {
    Write-Host ("--- configuring " + $port + " (rate index " + $rateIndex + ", addr " + $addr + ") ---")
    $sp = NewPort $port 19200
    try { $sp.Open() } catch { Write-Host ("   open fail"); return $false }
    Start-Sleep -Milliseconds 1200
    $e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    try{ $sp.DiscardInBuffer() }catch{}
    $sp.Write($e,0,$e.Length); Start-Sleep -Milliseconds 1500
    $ok = Asc (DrainPort $sp 1300)
    if (-not $ok) { Write-Host "   no OK -> not in config mode"; try{$sp.Close()}catch{}; $sp.Dispose(); return $false }
    Write-Host ("   +++ -> OK")
    Write-Host ("   ADDR=" + $addr + " -> " + (SendAndRead $sp ("AT+ADDR=" + $addr)))
    Write-Host ("   SYMBOL=" + $rateIndex + " -> " + (SendAndRead $sp ("AT+SYMBOL=" + $rateIndex) 2000))
    # SYMBOL write reboots the module -> reopen
    try { $sp.Close() } catch {}
    $sp.Dispose()
    Start-Sleep -Seconds 8
    $sp2 = NewPort $port 19200
    try { $sp2.Open() } catch { Write-Host ("   reopen fail"); return $false }
    Start-Sleep -Milliseconds 1500
    $e2=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    try{ $sp2.DiscardInBuffer() }catch{}
    $sp2.Write($e2,0,$e2.Length); Start-Sleep -Milliseconds 1500
    [void](DrainPort $sp2 1200)
    Write-Host ("   verify ADDR  : " + (SendAndRead $sp2 'AT+ADDR?'))
    Write-Host ("   verify SYMBOL: " + (SendAndRead $sp2 'AT+SYMBOL?'))
    Write-Host ("   verify UART  : " + (SendAndRead $sp2 'AT+UART?'))
    Write-Host ("   AT+EXIT=1    : " + (SendAndRead $sp2 'AT+EXIT=1'))
    try { $sp2.Close() } catch {}
    $sp2.Dispose()
    return $true
}

Write-Host '########## configure BOTH modules identically ##########'
[void](ConfigureModule 'COM8' 4 1)
Start-Sleep -Seconds 1
[void](ConfigureModule 'COM9' 4 1)
Start-Sleep -Seconds 2

Write-Host ''
Write-Host '########## loopback (both 19200 8N1) ##########'
$a = NewPort 'COM8' 19200
$b = NewPort 'COM9' 19200
try { $a.Open() } catch { Write-Host "  COM8 fail"; exit 1 }
try { $b.Open() } catch { Write-Host "  COM9 fail"; $a.Close(); exit 1 }
$pat = [byte[]](0x01,0x03,0x00,0x00,0x00,0x01,0x84,0x0A)
$got = 0
for ($i=0; $i -lt 3; $i++) {
    try { $b.DiscardInBuffer() } catch {}
    $a.Write($pat,0,$pat.Length)
    $r = DrainPort $b 2500
    Write-Host ("  A->B " + ($i+1) + ": " + $(if($r.Length){Hexs $r}else{'(nothing)'}))
    if ($r.Length) { $got++ }
    Start-Sleep -Milliseconds 300
}
for ($i=0; $i -lt 3; $i++) {
    try { $a.DiscardInBuffer() } catch {}
    $b.Write($pat,0,$pat.Length)
    $r = DrainPort $a 2500
    Write-Host ("  B->A " + ($i+1) + ": " + $(if($r.Length){Hexs $r}else{'(nothing)'}))
    if ($r.Length) { $got++ }
    Start-Sleep -Milliseconds 300
}
try { $a.Close() } catch {}
try { $b.Close() } catch {}
$a.Dispose(); $b.Dispose()
Write-Host ''
if ($got -gt 0) { Write-Host '*** RADIO LINK WORKS ***' -ForegroundColor Green } else { Write-Host 'still no radio link' -ForegroundColor Yellow }
Write-Host 'done'
