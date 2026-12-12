# Final step: furnace side needs 8E1.
#   near module (COM8) UART = 19200 8N1   (PC side)
#   far  module (COM9) UART = 19200 8E1   (furnace side)
# The radio is a byte pipe, so the two UARTs may differ - verify, then read the furnace.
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

Write-Host '=== step 1: far module (COM9) UART -> 19200,8,E,1 ==='
$sp = NewPort 'COM9' 19200 'None'
try { $sp.Open() } catch { Write-Host "  COM9 open fail"; exit 1 }
Start-Sleep -Milliseconds 1200
$e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
try{ $sp.DiscardInBuffer() }catch{}
$sp.Write($e,0,$e.Length); Start-Sleep -Milliseconds 1500
Write-Host ("  +++ -> " + (Asc (DrainPort $sp 1300)))
$c=[System.Text.Encoding]::ASCII.GetBytes("AT+UART=19200,8,E,1`r`n")
$sp.Write($c,0,$c.Length); Start-Sleep -Milliseconds 1200
Write-Host ("  AT+UART=19200,8,E,1 -> " + (Asc (DrainPort $sp 2200)))
try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host '  waiting for reboot...'
Start-Sleep -Seconds 8

Write-Host ''
Write-Host '=== step 2: verify mixed-parity radio link still works ==='
$a = NewPort 'COM8' 19200 'None'
$b = NewPort 'COM9' 19200 'Even'
try { $a.Open() } catch { Write-Host "  COM8 fail"; exit 1 }
try { $b.Open() } catch { Write-Host "  COM9@8E1 fail"; $a.Close(); exit 1 }
$pat = [byte[]](0x01,0x03,0x00,0x00,0x00,0x01,0x84,0x0A)
$link = 0
for ($i=0; $i -lt 2; $i++) {
    try { $b.DiscardInBuffer() } catch {}
    $a.Write($pat,0,$pat.Length)
    $r = DrainPort $b 2500
    Write-Host ("  A->B " + ($i+1) + ": " + $(if($r.Length){Hexs $r}else{'(nothing)'}))
    if ($r.Length) { $link++ }
    Start-Sleep -Milliseconds 250
}
try { $b.Close() } catch {}
$b.Dispose()
if ($link -eq 0) {
    Write-Host ''
    Write-Host 'mixed parity breaks the link -> reverting far module to 8N1' -ForegroundColor Yellow
    $sp2 = NewPort 'COM9' 19200 'Even'
    try { $sp2.Open() } catch { Write-Host "  cannot reopen"; $a.Close(); exit 1 }
    Start-Sleep -Milliseconds 1200
    $e3=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    try{ $sp2.DiscardInBuffer() }catch{}
    $sp2.Write($e3,0,$e3.Length); Start-Sleep -Milliseconds 1500
    [void](DrainPort $sp2 1200)
    $c3=[System.Text.Encoding]::ASCII.GetBytes("AT+UART=19200,8,N,1`r`n")
    $sp2.Write($c3,0,$c3.Length); Start-Sleep -Milliseconds 1200
    Write-Host ("  revert -> " + (Asc (DrainPort $sp2 2000)))
    try { $sp2.Close() } catch {}
    $sp2.Dispose()
    try { $a.Close() } catch {}
    $a.Dispose()
    Write-Host '  far module back to 8N1; furnace needs AFC=1 (8N1) on its front panel.'
    Write-Host 'done'
    exit
}

Write-Host ''
Write-Host '=== step 3: read the furnace through the radio ==='
function Aibus([int]$ad,[int]$code){
    $cs=($code*256+0x52+$ad) -band 0xFFFF
    return [byte[]]([byte](0x80+$ad),[byte](0x80+$ad),[byte]0x52,[byte]$code,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
}
function CheckAibus([byte[]]$r,[int]$ad){
    if($null -eq $r -or $r.Length -lt 10){ return $null }
    for($o=0;$o -le ($r.Length-10);$o++){
        $pv=[int]$r[$o]+256*[int]$r[$o+1]
        $sv=[int]$r[$o+2]+256*[int]$r[$o+3]
        $mv=[int]$r[$o+4]; $st=[int]$r[$o+5]
        $dat=[int]$r[$o+6]+256*[int]$r[$o+7]
        $crc=[int]$r[$o+8]+256*[int]$r[$o+9]
        if((($pv+$sv+$mv+$st*256+$dat+$ad) -band 0xFFFF) -eq $crc){
            return [pscustomobject]@{PV=$pv;SV=$sv;MV=$mv;ST=$st;DATA=$dat}
        }
    }
    return $null
}
$hit = 0
foreach ($ad in @(1,0,2,3,5)) {
    $f = Aibus $ad 0x00
    try { $a.DiscardInBuffer() } catch {}
    $a.Write($f,0,$f.Length)
    $rx = DrainPort $a 2800
    if ($rx.Length -eq 0) { Write-Host ("  addr=" + $ad + "  (no reply)"); continue }
    $d = CheckAibus $rx $ad
    if ($d) {
        $hit++
        $t = [math]::Round($d.PV / 10.0, 1)
        Write-Host ("  *** addr=" + $ad + "  PV=" + $d.PV + " (" + $t + " C)  SV=" + $d.SV + "  MV=" + $d.MV + "  ST=0x" + $d.ST.ToString('X2')) -ForegroundColor Green
        Write-Host ("      raw: " + (Hexs $rx))
    } else {
        Write-Host ("  addr=" + $ad + "  raw=" + (Hexs $rx) + "  [" + (Asc $rx) + "]")
    }
}
try { $a.Close() } catch {}
$a.Dispose()
Write-Host ''
if ($hit -gt 0) { Write-Host ("*** FURNACE REPLY OK ***") -ForegroundColor Green }
else { Write-Host 'no furnace reply' -ForegroundColor Yellow }
Write-Host 'done'
