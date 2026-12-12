# Fix the far module (COM9) so it matches the near module (COM8):
#   ADDR 0 -> 1,  air rate 9.6 -> 19.2 kbps
param([string]$PortName = 'COM9', [int]$Baud = 19200)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 100; $sp.WriteTimeout = 1000
$sp.DtrEnable = $true; $sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAIL: " + $_.Exception.Message); exit 1 }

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
function Ask([string]$c){ Tx ($c + "`r`n"); Start-Sleep -Milliseconds 800; return (A (Drain 1600)) }

Write-Host ("=== fixing far module on " + $PortName + " ===")
Start-Sleep -Milliseconds 1200
Tx "+++`r`n"
Start-Sleep -Milliseconds 1500
Write-Host ("  +++ -> " + (A (Drain 1500)))
Write-Host ''

Write-Host '--- before ---'
Write-Host ("  ADDR   : " + (Ask 'AT+ADDR?'))
Write-Host ("  SYMBOL : " + (Ask 'AT+SYMBOL?'))
Write-Host ''

Write-Host '--- set address 0 -> 1 ---'
Write-Host ("  AT+ADDR=1 -> " + (Ask 'AT+ADDR=1'))
Write-Host ("  verify    -> " + (Ask 'AT+ADDR?'))
Write-Host ''

Write-Host '--- set air rate 9.6 -> 19.2 ---'
$tries = @('AT+SYMBOL=19.2','AT+SYMBOL=19200','AT+SYMBOL=19.2,9.6','AT+SYMBOL=5','AT+SYMBOL=4')
foreach ($t in $tries) {
    $r = Ask $t
    Write-Host ("  " + $t.PadRight(22) + " -> " + $(if($r){$r}else{'(none)'}))
    if ($r -match 'OK' -and $r -notmatch 'ERROR') {
        $v = Ask 'AT+SYMBOL?'
        Write-Host ("  verify -> " + $v)
        if ($v -match '19\.2') { Write-Host '  air rate now 19.2 kbps' -ForegroundColor Green; break }
    }
    Start-Sleep -Milliseconds 200
}
Write-Host ''

Write-Host '--- final config ---'
foreach ($q in @('AT+ADDR?','AT+SYMBOL?','AT+FREQ?','AT+PWR?','AT+UART?')) {
    Write-Host ("  " + $q.PadRight(13) + " -> " + (Ask $q))
}
Write-Host ''
Write-Host '--- back to DATA mode ---'
Write-Host ("  AT+EXIT=1 -> " + (Ask 'AT+EXIT=1'))

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
