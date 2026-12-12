# Read the second module's full configuration on COM9.
param([string]$PortName = 'COM9', [int]$Baud = 19200)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 100; $sp.WriteTimeout = 1000
$sp.DtrEnable = $true; $sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }
Write-Host ("port " + $PortName + " opened @ " + $Baud + " 8N1")

function Drain([int]$ms){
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
function A([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function Tx([string]$t){ try{ $sp.DiscardInBuffer() }catch{}; $b=[System.Text.Encoding]::ASCII.GetBytes($t); $sp.Write($b,0,$b.Length) }

Write-Host ''
Write-Host '=== entering CONFIG mode (+++ with 1.2s guard) ==='
Start-Sleep -Milliseconds 1200
Tx "+++`r`n"
Start-Sleep -Milliseconds 1500
$r = A (Drain 1500)
Write-Host ("  +++ -> " + $(if($r){$r}else{'(none)'}))

Write-Host ''
if (-not $r) {
    Write-Host '  no OK -> trying other baud rates' -ForegroundColor Yellow
    try { $sp.Close() } catch {}
    $sp.Dispose()
    foreach ($b in @(9600, 4800, 38400, 57600, 115200)) {
        $sp2 = New-Object System.IO.Ports.SerialPort($PortName, $b, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp2.ReadTimeout = 100; $sp2.WriteTimeout = 800
        $sp2.DtrEnable = $true; $sp2.RtsEnable = $true
        try { $sp2.Open() } catch { continue }
        Start-Sleep -Milliseconds 1200
        $e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
        try{ $sp2.DiscardInBuffer() }catch{}
        $sp2.Write($e,0,$e.Length)
        Start-Sleep -Milliseconds 1400
        $buf=New-Object 'System.Byte[]' 128
        $c=0; try{ $c=$sp2.Read($buf,0,128) }catch{ $c=0 }
        $t = if($c -gt 0){ -join ($buf[0..($c-1)] | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} }) } else { '(none)' }
        Write-Host ("  " + $b + " +++ -> " + $t)
        try { $sp2.Close() } catch {}
        $sp2.Dispose()
    }
    Write-Host ''
    Write-Host 'done'
    exit
}

Write-Host '=== module configuration ==='
foreach ($q in @('AT+VER?','AT+ADDR?','AT+FREQ?','AT+SYMBOL?','AT+PWR?','AT+UART?','AT+EUI?','AT+TIME?')) {
    Tx ($q + "`r`n")
    Start-Sleep -Milliseconds 800
    $res = A (Drain 1800)
    Write-Host ("  " + $q.PadRight(13) + " -> " + $(if($res){$res}else{'(no reply)'}))
}

Write-Host ''
Write-Host '=== leaving config mode (AT+EXIT=1) ==='
Tx "AT+EXIT=1`r`n"
Start-Sleep -Milliseconds 900
Write-Host ("  -> " + (A (Drain 900)))

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
