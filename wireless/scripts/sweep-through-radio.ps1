# Thorough address sweep through the radio link.
# IMPORTANT: the module UART is 19200 8N1, so ALL probing must use 19200 8N1.
# (changing baud on the PC side just mis-frames inside the module)
param(
    [string]$PortName = 'COM8',
    [int]$Baud = 19200,
    [int]$WindowMs = 700
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 80
$sp.WriteTimeout = 800
$sp.DtrEnable = $true
$sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

function Drain([int]$ms) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $last = 0
    while ($sw.ElapsedMilliseconds -lt $ms) {
        $buf = New-Object 'System.Byte[]' 128
        $n = 0
        try { $n = $sp.Read($buf, 0, 128) } catch { $n = 0 }
        if ($n -gt 0) { for ($i=0;$i -lt $n;$i++){ $acc.Add($buf[$i]) }; $last = $sw.ElapsedMilliseconds }
        else { if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 150) { break }; Start-Sleep -Milliseconds 8 }
    }
    return ,$acc.ToArray()
}
function Ascii([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function HexOf([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }

function Crc16([byte[]]$d,[int]$len){
    $crc=0xFFFF
    for($i=0;$i -lt $len;$i++){
        $crc=$crc -bxor $d[$i]
        for($j=0;$j -lt 8;$j++){ if($crc -band 1){$crc=(($crc -shr 1) -bxor 0xA001)}else{$crc=($crc -shr 1)} }
    }
    return $crc -band 0xFFFF
}
function Aibus([int]$a,[int]$code){
    $cs=($code*256+0x52+$a) -band 0xFFFF
    return [byte[]]([byte](0x80+$a),[byte](0x80+$a),[byte]0x52,[byte]$code,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
}
function Rtu([int]$sl,[int]$fn,[int]$reg,[int]$cnt){
    $b=New-Object 'System.Byte[]' 8
    $b[0]=[byte]$sl; $b[1]=[byte]$fn
    $b[2]=[byte](($reg -shr 8) -band 0xFF); $b[3]=[byte]($reg -band 0xFF)
    $b[4]=[byte](($cnt -shr 8) -band 0xFF); $b[5]=[byte]($cnt -band 0xFF)
    $c=Crc16 $b 6
    $b[6]=[byte]($c -band 0xFF); $b[7]=[byte](($c -shr 8) -band 0xFF)
    return $b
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
            return ("AIBUS addr="+$a+" PV="+$pv+" SV="+$sv+" MV="+$mv+" ST=0x"+$st.ToString('X2'))
        }
    }
    return $null
}
function CheckRtu([byte[]]$r){
    if($null -eq $r -or $r.Length -lt 5){ return $null }
    $c=Crc16 $r ($r.Length-2)
    if((($r[$r.Length-2]) -bor (($r[$r.Length-1]) -shl 8)) -eq $c){ return ('MODBUS OK raw=' + (HexOf $r)) }
    return $null
}

function Ensure-DataMode {
    Start-Sleep -Milliseconds 1200
    $e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    try{ $sp.DiscardInBuffer() }catch{}
    $sp.Write($e,0,$e.Length)
    Start-Sleep -Milliseconds 1400
    [void](Drain 600)
    $x=[System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
    $sp.Write($x,0,$x.Length)
    Start-Sleep -Milliseconds 900
    [void](Drain 600)
}

Write-Host '=== ensuring module is in transparent DATA mode ==='
Ensure-DataMode
Write-Host '  done'
Write-Host ''
Write-Host ("=== AIBUS address sweep 0..32 (19200 8N1, param 0x00) ===")
$hits = @()
for ($a = 0; $a -le 32; $a++) {
    $f = Aibus $a 0x00
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write($f,0,$f.Length)
    $rx = Drain $WindowMs
    $v = CheckAibus $rx $a
    if ($v) { Write-Host ("  *** " + $v) -ForegroundColor Green; $hits += $v }
    elseif ($rx.Length -gt 0) { Write-Host ("  addr=" + $a + " raw=" + (HexOf $rx) + " [" + (Ascii $rx) + "]") }
}
Write-Host ''
Write-Host '=== Modbus RTU slave sweep 1..12 (19200 8N1) ==='
foreach ($sl in 1..12) {
    foreach ($fn in @(3,4)) {
        $f = Rtu $sl $fn 0 1
        try { $sp.DiscardInBuffer() } catch {}
        $sp.Write($f,0,$f.Length)
        $rx = Drain $WindowMs
        $v = CheckRtu $rx
        if ($v) { Write-Host ("  *** slave=" + $sl + " fn=" + $fn + "  " + $v) -ForegroundColor Green; $hits += $v }
        elseif ($rx.Length -gt 0) { Write-Host ("  slave=" + $sl + " fn=" + $fn + " raw=" + (HexOf $rx) + " [" + (Ascii $rx) + "]") }
    }
}

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
if ($hits.Count -gt 0) { Write-Host ("FOUND " + $hits.Count + " valid replies") -ForegroundColor Green }
else { Write-Host 'no valid reply from any address' -ForegroundColor Yellow }
Write-Host 'done'
