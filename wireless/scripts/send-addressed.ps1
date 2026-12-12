# Use AT+SEND=<addr>,<len>,<hex> to transmit furnace frames with an explicit destination address.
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
        else { if($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 350){ break }; Start-Sleep -Milliseconds 10 }
    }
    return ,$acc.ToArray()
}
function Ascii([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function HexOf([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }
function Tx([string]$t){ try{ $sp.DiscardInBuffer() }catch{}; $b=[System.Text.Encoding]::ASCII.GetBytes($t); $sp.Write($b,0,$b.Length) }

function SendAddressed([int]$dest, [string]$hexData) {
    $len = $hexData.Length / 2
    $cmd = "AT+SEND=" + $dest + "," + [int]$len + "," + $hexData
    Tx ($cmd + "`r`n")
    Start-Sleep -Milliseconds 700
    $ack = Drain 1200
    $ackTxt = Ascii $ack
    Write-Host ("  SEND -> dest=" + $dest + " len=" + [int]$len + " data=" + $hexData)
    Write-Host ("    ack: " + $ackTxt)
    # wait for a possible reply coming back through the radio
    $rx = Drain 3000
    if ($rx.Length -gt 0) {
        Write-Host ("    RX : " + (HexOf $rx) + "   [" + (Ascii $rx) + "]") -ForegroundColor Green
    } else {
        Write-Host "    RX : (none)"
    }
    Write-Host ''
    return $rx
}

Write-Host '=== entering config mode ==='
Start-Sleep -Milliseconds 1200
Tx "+++`r`n"
Start-Sleep -Milliseconds 1500
Write-Host ("  +++ -> " + (Ascii (Drain 1200)))
Write-Host ''

Write-Host '=== Modbus RTU read: slave 1, FC03, reg 0, 1 register ==='
SendAddressed 1 '010300000001840A'
Write-Host '=== Modbus RTU read: slave 5, FC03, reg 0, 3 registers ==='
SendAddressed 1 '050300000003040E'
Write-Host '=== Modbus RTU read: slave 5, FC04, reg 90, 3 registers ==='
SendAddressed 1 '0504005A0003'
Write-Host '=== AIBUS read: addr 1, param 0x00 ==='
SendAddressed 1 '8181520000005300'
Write-Host '=== AIBUS read: addr 5, param 0x00 ==='
SendAddressed 1 '8585520000005700'
Write-Host '=== broadcast-ish: dest 0 ==='
SendAddressed 0 '010300000001840A'
Write-Host '=== dest 2 ==='
SendAddressed 2 '010300000001840A'

try { $sp.Close() } catch {}
$sp.Dispose()
Write-Host 'done'
