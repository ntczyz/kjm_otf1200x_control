# Correct UART syntax is AT+UART=<baud>,<data>,<N|E|O>,<stop>
# Set the far module (COM9) to 19200,8,E,1 so it matches the Yudian furnace (8E1),
# then read the furnace through the radio from COM8.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function DrainPort($sp, [int]$ms){
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $acc=New-Object System.Collections.Generic.List[byte]
    $last=0
    while($sw.ElapsedMilliseconds -lt $ms){
        $buf=New-Object 'System.Byte[]' 256
        $n=0
        try{ $n=$sp.Read($buf,0,256) }catch{ $n=0 }
        if($n -gt 0){ for($i=0;$i -lt $n;$i++){ $acc.Add($buf[$i]) }; $last=$sw.ElapsedMilliseconds }
        else { if($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 300){ break }; Start-Sleep -Milliseconds 10 }
    }
    return ,$acc.ToArray()
}
function Asc([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function Hexs([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }

Write-Host '########## STEP 1: far module UART -> 19200,8,E,1 ##########'
$sp = New-Object System.IO.Ports.SerialPort('COM9',19200,[System.IO.Ports.Parity]::None,8,[System.IO.Ports.StopBits]::One)
$sp.ReadTimeout=100; $sp.WriteTimeout=1000; $sp.DtrEnable=$true; $sp.RtsEnable=$true
try { $sp.Open() } catch { Write-Host ("  COM9 open fail: " + $_.Exception.Message); exit 1 }
Start-Sleep -Milliseconds 1200
$e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
$sp.Write($e,0,$e.Length); Start-Sleep -Milliseconds 1500
Write-Host ("  +++ -> " + (Asc (DrainPort $sp 1500)))

$cmd = "AT+UART=19200,8,E,1`r`n"
try{ $sp.DiscardInBuffer() }catch{}
$b=[System.Text.Encoding]::ASCII.GetBytes($cmd)
$sp.Write($b,0,$b.Length); Start-Sleep -Milliseconds 1200
Write-Host ("  AT+UART=19200,8,E,1 -> " + (Asc (DrainPort $sp 2000)))

# module may reboot; wait and re-enter config to verify (now at 8E1 -> must open port as Even!)
try { $sp.Close() } catch {}
$sp.Dispose()
Start-Sleep -Seconds 4

Write-Host '  re-opening port at 19200 8E1 to verify...'
$spE = New-Object System.IO.Ports.SerialPort('COM9',19200,[System.IO.Ports.Parity]::Even,8,[System.IO.Ports.StopBits]::One)
$spE.ReadTimeout=100; $spE.WriteTimeout=1000; $spE.DtrEnable=$true; $spE.RtsEnable=$true
try { $spE.Open() } catch { Write-Host ("  COM9@8E1 open fail: " + $_.Exception.Message); }
if ($spE.IsOpen) {
    Start-Sleep -Milliseconds 1200
    $e2=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    $spE.Write($e2,0,$e2.Length); Start-Sleep -Milliseconds 1500
    Write-Host ("  +++ @8E1 -> " + (Asc (DrainPort $spE 1500)))
    $q=[System.Text.Encoding]::ASCII.GetBytes("AT+UART?`r`n")
    $spE.Write($q,0,$q.Length); Start-Sleep -Milliseconds 800
    Write-Host ("  AT+UART? -> " + (Asc (DrainPort $spE 1600)))
    $x=[System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
    $spE.Write($x,0,$x.Length); Start-Sleep -Milliseconds 900
    Write-Host ("  AT+EXIT=1 -> " + (Asc (DrainPort $spE 900)))
    try { $spE.Close() } catch {}
    $spE.Dispose()
}

Write-Host ''
Write-Host '########## STEP 2: read furnace through the radio (COM8 @ 19200 8N1) ##########'
$sp2 = New-Object System.IO.Ports.SerialPort('COM8',19200,[System.IO.Ports.Parity]::None,8,[System.IO.Ports.StopBits]::One)
$sp2.ReadTimeout=100; $sp2.WriteTimeout=1000; $sp2.DtrEnable=$true; $sp2.RtsEnable=$true
try { $sp2.Open() } catch { Write-Host ("  COM8 open fail: " + $_.Exception.Message); exit 1 }

function Aibus([int]$a,[int]$code){
    $cs=($code*256+0x52+$a) -band 0xFFFF
    return [byte[]]([byte](0x80+$a),[byte](0x80+$a),[byte]0x52,[byte]$code,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
}
function CheckAibus([byte[]]$r,[int]$a){
    if($null -eq $r -or $r.Length -lt 10){ return $null }
    for($o=0;$o -le ($r.Length-10);$o++){
        $pv=[int]$r[$o]+256*[int]$r[$o+1]
        $sv=[int]$r[$o+2]+256*[int]$r[$o+3]
        $mv=[int]$r[$o+4]; $st=[int]$r[$o+5]
        $dat=[int]$r[$o+6]+256*[int]$r[$o+7]
        $crc=[int]$r[$o+8]+256*[int]$r[$o+9]
        if((($pv+$sv+$mv+$st*256+$dat+$a) -band 0xFFFF) -eq $crc){
            return [pscustomobject]@{PV=$pv;SV=$sv;MV=$mv;ST=$st;DATA=$dat}
        }
    }
    return $null
}

$hit = 0
foreach ($addr in @(1,0,2,3,5)) {
    $f = Aibus $addr 0x00
    try { $sp2.DiscardInBuffer() } catch {}
    $sp2.Write($f,0,$f.Length)
    $rx = DrainPort $sp2 2800
    if ($rx.Length -eq 0) { Write-Host ("  addr=" + $addr + "  (no reply)"); continue }
    $d = CheckAibus $rx $addr
    if ($d) {
        $hit++
        Write-Host ("  *** addr=" + $addr + "  PV=" + $d.PV + "  SV=" + $d.SV + "  MV=" + $d.MV + "  ST=0x" + $d.ST.ToString('X2') + "  DATA=" + $d.DATA) -ForegroundColor Green
        Write-Host ("      raw: " + (Hexs $rx))
    } else {
        Write-Host ("  addr=" + $addr + "  raw=" + (Hexs $rx) + "  [" + (Asc $rx) + "]")
    }
}
try { $sp2.Close() } catch {}
$sp2.Dispose()
Write-Host ''
if ($hit -gt 0) { Write-Host ("FURNACE REPLY OK: " + $hit) -ForegroundColor Green }
else { Write-Host 'no furnace reply yet' -ForegroundColor Yellow }
Write-Host 'done'
