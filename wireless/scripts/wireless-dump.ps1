# AIBUS read-only dump tuned for the TPUNB wireless link.
# NOTE: must accumulate bytes until the line goes quiet - a single Read() can
# return a partial frame through the radio.
param(
    [string]$PortName = 'COM8',
    [int]$Baud = 19200,
    [int]$Addr = 1,
    [int]$From = 0x00,
    [int]$To = 0x36,
    [int]$TimeoutMs = 2500,
    [int]$QuietMs = 400
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function S16([int]$v){ if($v -gt 32767){ return ($v - 65536) }; return $v }
function NewAibus([int]$a,[int]$code){
    $cs=($code*256+0x52+$a) -band 0xFFFF
    return [byte[]]([byte](0x80+$a),[byte](0x80+$a),[byte]0x52,[byte]$code,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
}
function DecodeAibus([byte[]]$r,[int]$a){
    if($null -eq $r -or $r.Length -lt 10){ return $null }
    for($o=0;$o -le ($r.Length-10);$o++){
        $pv=[int]$r[$o]+256*[int]$r[$o+1]
        $sv=[int]$r[$o+2]+256*[int]$r[$o+3]
        $mv=[int]$r[$o+4]; $st=[int]$r[$o+5]
        $dat=[int]$r[$o+6]+256*[int]$r[$o+7]
        $crc=[int]$r[$o+8]+256*[int]$r[$o+9]
        if((($pv+$sv+$mv+$st*256+$dat+$a) -band 0xFFFF) -eq $crc){
            return [pscustomobject]@{PV=$pv;SV=$sv;MV=[int](S16 $mv);ST=$st;DATA=[int](S16 $dat);DATAraw=$dat}
        }
    }
    return $null
}
function DrainPort($sp,[int]$ms,[int]$quiet){
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $acc=New-Object System.Collections.Generic.List[byte]
    $last=0
    while($sw.ElapsedMilliseconds -lt $ms){
        $buf=New-Object 'System.Byte[]' 256
        $n=0
        try{ $n=$sp.Read($buf,0,256) }catch{ $n=0 }
        if($n -gt 0){ for($i=0;$i -lt $n;$i++){ $acc.Add($buf[$i]) }; $last=$sw.ElapsedMilliseconds }
        else { if($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt $quiet){ break }; Start-Sleep -Milliseconds 8 }
    }
    return ,$acc.ToArray()
}

$names=@{
0x00='PV/SV/MV/ST';0x01='HIAL';0x02='LoAL';0x03='HdAL';0x04='LdAL';0x05='AHYS';0x06='CtrL';0x07='P';0x08='I';0x09='d';0x0A='CtI';0x0B='InP';0x0C='dPt';0x0D='ScL';0x0E='ScH';0x0F='ALP';0x10='Scb';0x11='oP1';0x12='OPL';0x13='OPH';0x14='CF';0x15='Model';0x16='Addr';0x17='FILt';0x18='AMAn';0x19='Loc';0x1A='MV(man)';0x1B='Srun';0x1C='CHYS';0x1D='At';0x1E='SPL';0x1F='SPH';0x20='Fru';0x21='OHEF/OPH';0x22='Act';0x23='AdIS';0x24='Aut';0x25='P2';0x26='I2';0x27='d2';0x28='CtI2';0x29='Et';0x2A='SPr';0x2B='Pno';0x2C='PonP';0x2D='PAF';0x2E='STEP';0x2F='elapsed';0x30='event';0x31='OPrt';0x32='Strt';0x33='SPSL';0x34='SPSH';0x35='Ero';0x36='AF2'
}

$sp = New-Object System.IO.Ports.SerialPort($PortName,$Baud,[System.IO.Ports.Parity]::None,8,[System.IO.Ports.StopBits]::One)
$sp.ReadTimeout=100; $sp.WriteTimeout=1000
$sp.DtrEnable=$true; $sp.RtsEnable=$true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

Write-Host ("=== wireless AIBUS dump  " + $PortName + " @ " + $Baud + " 8N1  addr=" + $Addr + " ===")
Write-Host ''

$rows=@(); $bad=0
for ($code=$From; $code -le $To; $code++) {
    $f = NewAibus $Addr $code
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write($f,0,$f.Length)
    $rx = DrainPort $sp $TimeoutMs $QuietMs
    if ($rx.Length -eq 0) { $bad++; continue }
    $d = DecodeAibus $rx $Addr
    if ($null -eq $d) { $bad++; continue }
    $nm = $names[[int]$code]; if (-not $nm) { $nm = '' }
    $rows += [pscustomobject]@{
        Code = ('0x{0:X2}' -f $code); Name = $nm; Value = $d.DATA; Raw = $d.DATAraw
        PV = $d.PV; SV = $d.SV; MV = $d.MV; ST = ('0x{0:X2}' -f $d.ST)
    }
    Start-Sleep -Milliseconds 60
}
try { $sp.Close() } catch {}
$sp.Dispose()

Write-Host ''
$rows | Format-Table -AutoSize
Write-Host ("read OK: " + $rows.Count + "   failed: " + $bad)
$out='C:\Users\endmin\Documents\Deepseek\scripts\wireless-furnace-dump.csv'
$rows | Export-Csv -Path $out -NoTypeInformation -Encoding UTF8
Write-Host ("saved: " + $out)

Write-Host ''
Write-Host '=== live samples ==='
$sp2 = New-Object System.IO.Ports.SerialPort($PortName,$Baud,[System.IO.Ports.Parity]::None,8,[System.IO.Ports.StopBits]::One)
$sp2.ReadTimeout=100; $sp2.WriteTimeout=1000; $sp2.DtrEnable=$true; $sp2.RtsEnable=$true
try { $sp2.Open() } catch { Write-Host '  reopen failed'; exit }
for ($i=1; $i -le 5; $i++) {
    $f = NewAibus $Addr 0x00
    try { $sp2.DiscardInBuffer() } catch {}
    $sp2.Write($f,0,$f.Length)
    $rx = DrainPort $sp2 $TimeoutMs $QuietMs
    $d = DecodeAibus $rx $Addr
    if ($d) {
        $t=[math]::Round($d.PV/10.0,1)
        Write-Host ("  #" + $i + "  PV=" + $d.PV + " (" + $t + " C)  SV=" + $d.SV + "  MV=" + $d.MV + "  ST=0x" + $d.ST.ToString('X2'))
    } else { Write-Host ("  #" + $i + "  no valid frame") }
    Start-Sleep -Milliseconds 300
}
try { $sp2.Close() } catch {}
$sp2.Dispose()
Write-Host ''
Write-Host 'done'
