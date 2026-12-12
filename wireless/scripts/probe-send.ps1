# Explore AT+SEND= (addressed transmission) and channel/device params.
param([string]$PortName = 'COM8', [int]$Baud = 19200)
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
function Ascii([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function HexOf([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }

function Tx([string]$t){ try{ $sp.DiscardInBuffer() }catch{}; $b=[System.Text.Encoding]::ASCII.GetBytes($t); $sp.Write($b,0,$b.Length) }

Write-Host '=== entering config mode ==='
Start-Sleep -Milliseconds 1200
Tx "+++`r`n"
Start-Sleep -Milliseconds 1500
Write-Host ("  +++ -> " + (Ascii (Drain 1200)))
Tx "AT+VER?`r`n"; Start-Sleep -Milliseconds 800
Write-Host ("  AT+VER? -> " + (Ascii (Drain 1500)))

Write-Host ''
Write-Host '=== AT+SEND= syntax exploration (transmit-only, no config change) ==='
$sends = @(
  'AT+SEND=1,010300000001840A',
  'AT+SEND=1,010300000001840A,',
  'AT+SEND=01,03,00,00,00,01,84,0A',
  'AT+SEND=010300000001840A',
  'AT+SEND=1,255,010300000001840A',
  'AT+SEND=1,8,010300000001840A',
  'AT+SEND=1,"010300000001840A"'
)
foreach($s in $sends){
    Tx ($s + "`r`n")
    Start-Sleep -Milliseconds 900
    $r = Drain 1800
    $show = if($r.Length){ (Ascii $r) } else { '(none)' }
    Write-Host ("  " + $s.PadRight(38) + " -> " + $show)
    if($r.Length -and $r.Length -gt 12){ Write-Host ("      hex: " + (HexOf $r)) }
}

Write-Host ''
Write-Host '=== try writing channel / device (these are the addressing knobs) ==='
foreach($c in @('AT+CHANNEL=0,0','AT+CHANNEL=0,1','AT+CHANNEL=1','AT+DEV=1','AT+DEV=0','AT+DEV=4')){
    Tx ($c + "`r`n")
    Start-Sleep -Milliseconds 800
    $r = Drain 1500
    Write-Host ("  " + $c.PadRight(18) + " -> " + $(if($r.Length){ Ascii $r } else { '(none)' }))
}

Write-Host ''
Write-Host '=== current state readback ==='
foreach($q in @('AT+ADDR?','AT+FREQ?','AT+SYMBOL?','AT+PWR?','AT+UART?')){
    Tx ($q + "`r`n"); Start-Sleep -Milliseconds 700
    Write-Host ("  " + $q.PadRight(12) + " -> " + (Ascii (Drain 1500)))
}

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host ''
Write-Host 'done'
