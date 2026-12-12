# Verify BOTH modules are in transparent DATA mode, then retest the radio link.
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

$a = NewPort 'COM8' 19200 'None'
$b = NewPort 'COM9' 19200 'Even'
try { $a.Open() } catch { Write-Host ("COM8 fail: " + $_.Exception.Message); exit 1 }
try { $b.Open() } catch { Write-Host ("COM9 fail: " + $_.Exception.Message); $a.Close(); exit 1 }

Write-Host '=== mode check (AT answering means module is in CONFIG mode) ==='
try { $a.DiscardInBuffer() } catch {}
$q=[System.Text.Encoding]::ASCII.GetBytes("AT+VER?`r`n"); $a.Write($q,0,$q.Length)
Start-Sleep -Milliseconds 900
$ra = Asc (DrainPort $a 1400)
Write-Host ("  COM8 module: " + $(if($ra){'CONFIG mode [' + $ra + ']'}else{'DATA mode (AT silent) OK'}))

try { $b.DiscardInBuffer() } catch {}
$b.Write($q,0,$q.Length)
Start-Sleep -Milliseconds 900
$rb = Asc (DrainPort $b 1400)
Write-Host ("  COM9 module: " + $(if($rb){'CONFIG mode [' + $rb + ']'}else{'DATA mode (AT silent) OK'}))

# if either is in config mode, force it to data mode
foreach ($entry in @(@{Port=$a;Name='COM8';Cfg=$ra}, @{Port=$b;Name='COM9';Cfg=$rb})) {
    if ($entry.Cfg) {
        Write-Host ("  forcing " + $entry.Name + " to data mode...")
        $x=[System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
        $entry.Port.Write($x,0,$x.Length)
        Start-Sleep -Milliseconds 900
        Write-Host ("    -> " + (Asc (DrainPort $entry.Port 900)))
    }
}
Start-Sleep -Seconds 1

Write-Host ''
Write-Host '=== loopback retest ==='
$pattern = [byte[]](0x01,0x03,0x00,0x00,0x00,0x01,0x84,0x0A)
for ($i=0; $i -lt 3; $i++) {
    try { $b.DiscardInBuffer() } catch {}
    $a.Write($pattern,0,$pattern.Length)
    $rx = DrainPort $b 2500
    Write-Host ("  A->B try " + ($i+1) + ": " + $(if($rx.Length){Hexs $rx}else{'(nothing)'}))
    Start-Sleep -Milliseconds 300
}
for ($i=0; $i -lt 3; $i++) {
    try { $a.DiscardInBuffer() } catch {}
    $b.Write($pattern,0,$pattern.Length)
    $rx = DrainPort $a 2500
    Write-Host ("  B->A try " + ($i+1) + ": " + $(if($rx.Length){Hexs $rx}else{'(nothing)'}))
    Start-Sleep -Milliseconds 300
}

try { $a.Close() } catch {}
try { $b.Close() } catch {}
$a.Dispose(); $b.Dispose()
Write-Host 'done'
