# Make BOTH modules identical (19200 8N1) and retest the radio link.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function NewPort([string]$name,[int]$baud,[string]$par){
    $p = switch($par){ 'Even'{[System.IO.Ports.Parity]::Even}; 'Odd'{[System.IO.Ports.Parity]::Odd}; default{[System.IO.Ports.Parity]::None} }
    $sp = New-Object System.IO.Ports.SerialPort($name,$baud,$p,8,[System.IO.Ports.StopBits]::One)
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

Write-Host '=== step 1: far module (COM9, currently 8E1) back to 8N1 ==='
$sp = NewPort 'COM9' 19200 'Even'
try { $sp.Open() } catch { Write-Host "  COM9 open fail"; exit 1 }
Start-Sleep -Milliseconds 1200
$e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
try{ $sp.DiscardInBuffer() }catch{}
$sp.Write($e,0,$e.Length); Start-Sleep -Milliseconds 1500
Write-Host ("  +++ -> " + (Asc (DrainPort $sp 1200)))
$c=[System.Text.Encoding]::ASCII.GetBytes("AT+UART=19200,8,N,1`r`n")
$sp.Write($c,0,$c.Length); Start-Sleep -Milliseconds 1200
Write-Host ("  AT+UART=19200,8,N,1 -> " + (Asc (DrainPort $sp 2000)))
try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host '  waiting for module reboot...'
Start-Sleep -Seconds 8

Write-Host ''
Write-Host '=== step 2: verify both modules are identical ==='
foreach ($cfg in @(@{Port='COM8';Par='None'}, @{Port='COM9';Par='None'})) {
    $s = NewPort $cfg.Port 19200 $cfg.Par
    try { $s.Open() } catch { Write-Host ("  " + $cfg.Port + " open fail"); continue }
    Start-Sleep -Milliseconds 1200
    $ee=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    try{ $s.DiscardInBuffer() }catch{}
    $s.Write($ee,0,$ee.Length); Start-Sleep -Milliseconds 1500
    $ok = Asc (DrainPort $s 1200)
    Write-Host ("  " + $cfg.Port + " +++ -> " + $(if($ok){$ok}else{'(none)'}))
    if ($ok) {
        foreach ($q in @('AT+ADDR?','AT+SYMBOL?','AT+FREQ?','AT+UART?')) {
            $b=[System.Text.Encoding]::ASCII.GetBytes($q + "`r`n")
            $s.Write($b,0,$b.Length); Start-Sleep -Milliseconds 700
            Write-Host ("     " + $q.PadRight(11) + " -> " + (Asc (DrainPort $s 1300)))
        }
        $x=[System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
        $s.Write($x,0,$x.Length); Start-Sleep -Milliseconds 900
        [void](DrainPort $s 700)
    }
    try { $s.Close() } catch {}
    $s.Dispose()
    Start-Sleep -Milliseconds 400
}

Write-Host ''
Write-Host '=== step 3: loopback both at 19200 8N1 ==='
Start-Sleep -Seconds 2
$a = NewPort 'COM8' 19200 'None'
$b = NewPort 'COM9' 19200 'None'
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
if ($got -gt 0) { Write-Host 'RADIO LINK WORKS' -ForegroundColor Green } else { Write-Host 'still no radio link' -ForegroundColor Yellow }
Write-Host 'done'
