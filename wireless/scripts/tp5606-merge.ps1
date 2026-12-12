<#
  tp5606-merge.ps1 — 帝特 TP5606 无线透传模块 + 宇电温控表 协议合并工具

  背景
  ----
  模块的 AT 命令模式和炉子的 AIBUS/Modbus 是两套语言，直接混发会得到 ERROR,1。
  本工具把它们串成一条可控流程：
      [配置阶段] AT 命令读写模块参数 -> 退出命令模式
      [透传阶段] 模块变成一根无线串口线 -> 按炉子协议收发
  关键兼容点：模块 UART 必须和炉子一致。科晶炉子实测为 19200 8E1，
  而模块默认是 19200 8N1，所以必须先改 UART 再退出命令模式。

  用法
  ----
  .\tp5606-merge.ps1 -ListConfig                    读模块配置（需在命令模式）
  .\tp5606-merge.ps1 -SetUart 19200,8,1,Even        把模块 UART 改成 19200 8E1
  .\tp5606-merge.ps1 -ToDataMode                    退出命令模式，进透传
  .\tp5606-merge.ps1 -Probe                         透传模式下探测炉子
  .\tp5606-merge.ps1 -Full -Uart 19200,8,1,Even     一条龙：查配置->改UART->退出->探测

  注意：退出命令模式后 AT 不再响应，要重新配置必须断电重启模块（拔插 USB）。
#>
[CmdletBinding(DefaultParameterSetName = 'None')]
param(
    [string]$PortName = 'COM8',
    [string]$Uart = '19200,8,1,Even',

    [Parameter(ParameterSetName = 'List')]  [switch]$ListConfig,
    [Parameter(ParameterSetName = 'SetU')]  [switch]$SetUart,
    [Parameter(ParameterSetName = 'Data')]  [switch]$ToDataMode,
    [Parameter(ParameterSetName = 'Prob')]  [switch]$Probe,
    [Parameter(ParameterSetName = 'Full')]  [switch]$Full,

    [int]$WindowMs = 2500
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ---------- serial helpers -------------------------------------------------
$script:port = $null

function Open-Port([int]$baud, [string]$check) {
    if ($script:port -and $script:port.IsOpen) { $script:port.Close(); $script:port.Dispose() }
    $par = switch ($check) {
        'Even' { [System.IO.Ports.Parity]::Even }
        'Odd'  { [System.IO.Ports.Parity]::Odd }
        default { [System.IO.Ports.Parity]::None }
    }
    $script:port = New-Object System.IO.Ports.SerialPort($PortName, $baud, $par, 8, [System.IO.Ports.StopBits]::One)
    $script:port.ReadTimeout = 100
    $script:port.WriteTimeout = 1000
    $script:port.DtrEnable = $true
    $script:port.RtsEnable = $true
    $script:port.Open()
}

function Close-Port {
    if ($script:port) {
        try { $script:port.Close() } catch {}
        try { $script:port.Dispose() } catch {}
        $script:port = $null
    }
}

function Read-For([int]$win) {
    $acc = New-Object System.Collections.Generic.List[byte]
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = 0
    while ($sw.ElapsedMilliseconds -lt $win) {
        $buf = New-Object 'System.Byte[]' 256
        $n = 0
        try { $n = $script:port.Read($buf, 0, 256) } catch { $n = 0 }
        if ($n -gt 0) {
            for ($i = 0; $i -lt $n; $i++) { $acc.Add($buf[$i]) }
            $last = $sw.ElapsedMilliseconds
        } else {
            if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt 350) { break }
            Start-Sleep -Milliseconds 10
        }
    }
    return ,$acc.ToArray()
}

function Ascii([byte[]]$b) {
    return (-join ($b | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } }))
}

function HexStr([byte[]]$b) {
    return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ')
}

# ---------- AT command layer ----------------------------------------------
function Ask([string]$cmd, [int]$win = 0) {
    if ($win -le 0) { $win = $WindowMs }
    try { $script:port.DiscardInBuffer() } catch {}
    $b = [System.Text.Encoding]::ASCII.GetBytes($cmd + "`r`n")
    $script:port.Write($b, 0, $b.Length)
    return (Ascii (Read-For $win))
}

function Show-Config {
    Write-Host '=== module configuration (command mode required) ===' -ForegroundColor Cyan
    $probe = Ask 'AT+VER?'
    if ($probe -notmatch 'OK') {
        Write-Host '  !! no AT reply.' -ForegroundColor Red
        Write-Host '     The module is in transparent DATA mode.'
        Write-Host '     Unplug and replug the USB adapter (power cycle), then retry.' -ForegroundColor Yellow
        return $false
    }
    $items = @(
        @('AT+VER?',    'firmware'),
        @('AT+ADDR?',   'address'),
        @('AT+FREQ?',   'frequency'),
        @('AT+SYMBOL?', 'air rate'),
        @('AT+PWR?',    'tx power'),
        @('AT+UART?',   'uart'),
        @('AT+EUI?',    'EUI')
    )
    foreach ($it in $items) {
        $r = Ask $it[0]
        if (-not $r) { $r = '(no reply)' }
        Write-Host ("  " + $it[1].PadRight(12) + " : " + $r)
        Start-Sleep -Milliseconds 90
    }
    return $true
}

# ---------- furnace protocol layer ----------------------------------------
function Crc16Modbus([byte[]]$d, [int]$len) {
    $crc = 0xFFFF
    for ($i = 0; $i -lt $len; $i++) {
        $crc = $crc -bxor $d[$i]
        for ($j = 0; $j -lt 8; $j++) {
            if ($crc -band 1) { $crc = (($crc -shr 1) -bxor 0xA001) } else { $crc = ($crc -shr 1) }
        }
    }
    return $crc -band 0xFFFF
}

function New-AibusRead([int]$addr, [int]$code) {
    $cs = ($code * 256 + 0x52 + $addr) -band 0xFFFF
    return [byte[]]([byte](0x80 + $addr), [byte](0x80 + $addr), [byte]0x52, [byte]$code, 0, 0,
                    [byte]($cs -band 0xFF), [byte](($cs -shr 8) -band 0xFF))
}

function New-RtuRead([int]$slave, [int]$fn, [int]$reg, [int]$count) {
    $b = New-Object 'System.Byte[]' 8
    $b[0] = [byte]$slave; $b[1] = [byte]$fn
    $b[2] = [byte](($reg -shr 8) -band 0xFF); $b[3] = [byte]($reg -band 0xFF)
    $b[4] = [byte](($count -shr 8) -band 0xFF); $b[5] = [byte]($count -band 0xFF)
    $c = Crc16Modbus $b 6
    $b[6] = [byte]($c -band 0xFF); $b[7] = [byte](($c -shr 8) -band 0xFF)
    return $b
}

function Decode-Aibus([byte[]]$r, [int]$addr) {
    if ($null -eq $r -or $r.Length -lt 10) { return $null }
    for ($o = 0; $o -le ($r.Length - 10); $o++) {
        $pv = [int]$r[$o] + 256 * [int]$r[$o+1]
        $sv = [int]$r[$o+2] + 256 * [int]$r[$o+3]
        $mv = [int]$r[$o+4]; $st = [int]$r[$o+5]
        $dat = [int]$r[$o+6] + 256 * [int]$r[$o+7]
        $crc = [int]$r[$o+8] + 256 * [int]$r[$o+9]
        if ((($pv + $sv + $mv + $st*256 + $dat + $addr) -band 0xFFFF) -eq $crc) {
            return [pscustomobject]@{ PV=$pv; SV=$sv; MV=$mv; ST=$st; DATA=$dat }
        }
    }
    return $null
}

function Find-Reply([byte[]]$rx, [string]$mode, [int]$addr) {
    if ($null -eq $rx -or $rx.Length -eq 0) { return $null }
    if ($mode -eq 'aibus') {
        $d = Decode-Aibus $rx $addr
        if ($d) { return ('AIBUS OK addr=' + $addr + ' PV=' + $d.PV + ' SV=' + $d.SV + ' MV=' + $d.MV + ' ST=0x' + $d.ST.ToString('X2')) }
        return $null
    }
    # modbus
    if ($rx.Length -ge 5) {
        $c = Crc16Modbus $rx ($rx.Length - 2)
        if ((($rx[$rx.Length-2]) -bor (($rx[$rx.Length-1]) -shl 8)) -eq $c) {
            return ('MODBUS OK len=' + $rx.Length + ' raw=' + (HexStr $rx))
        }
    }
    return $null
}

function Run-Probe {
    Write-Host ''
    Write-Host '=== furnace protocol probe (transparent mode) ===' -ForegroundColor Cyan
    $cases = @(
        @('aibus',  19200, 'Even', 'addr=1 param 0x00', (New-AibusRead 1 0x00)),
        @('aibus',  19200, 'Even', 'addr=5 param 0x00', (New-AibusRead 5 0x00)),
        @('aibus',  19200, 'Even', 'addr=3 param 0x00', (New-AibusRead 3 0x00)),
        @('aibus',   9600, 'Even', 'addr=1 param 0x00', (New-AibusRead 1 0x00)),
        @('modbus',  9600, 'None', 'slave=1 FC03 reg0',  (New-RtuRead 1 3 0 1)),
        @('modbus',  9600, 'None', 'slave=5 FC04 reg90', (New-RtuRead 5 4 90 3)),
        @('modbus', 19200, 'None', 'slave=1 FC03 reg0',  (New-RtuRead 1 3 0 1)),
        @('modbus', 19200, 'None', 'slave=5 FC03 reg0',  (New-RtuRead 5 3 0 3))
    )
    $hit = 0
    foreach ($c in $cases) {
        $mode = $c[0]; $baud = [int]$c[1]; $check = $c[2]; $desc = $c[3]; $frame = $c[4]
        $addr = 1
        if ($desc -match 'addr=(\d+)')   { $addr = [int]$Matches[1] }
        if ($desc -match 'slave=(\d+)')  { $addr = [int]$Matches[1] }
        try {
            Open-Port $baud $check
        } catch {
            Write-Host ("  " + $desc.PadRight(24) + " OPEN FAIL")
            continue
        }
        try { $script:port.DiscardInBuffer() } catch {}
        $script:port.Write($frame, 0, $frame.Length)
        $rx = Read-For $WindowMs
        $verdict = Find-Reply $rx $mode $addr
        $tag = if ($verdict) { '<<< ' + $verdict; $hit++ } else {
            if ($rx.Length -gt 0) { 'rx=' + (HexStr $rx) + ' [' + (Ascii $rx) + ']' } else { '(no reply)' }
        }
        Write-Host ("  " + $baud + "/" + $check.PadRight(4) + " " + $desc.PadRight(24) + " -> " + $tag)
        Start-Sleep -Milliseconds 200
    }
    Close-Port
    Write-Host ''
    if ($hit -gt 0) { Write-Host ("  VALID REPLIES: " + $hit) -ForegroundColor Green }
    else { Write-Host '  no valid furnace reply' -ForegroundColor Yellow }
}

# ---------- main ----------------------------------------------------------
try {
    Open-Port 19200 'None'
} catch {
    Write-Host ("cannot open " + $PortName + " : " + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
Write-Host ("port " + $PortName + " opened @19200 8N1")

if ($ListConfig) {
    [void](Show-Config)
}
elseif ($SetUart) {
    if (-not (Show-Config)) { Close-Port; exit 1 }
    Write-Host ''
    Write-Host ("=== setting UART to " + $Uart + " ===") -ForegroundColor Cyan
    $r = Ask ("AT+UART=" + $Uart)
    Write-Host ("  AT+UART=" + $Uart + "  ->  " + $r)
    Start-Sleep -Milliseconds 400
    $r2 = Ask 'AT+UART?'
    Write-Host ("  verify: " + $r2)
}
elseif ($ToDataMode) {
    [void](Show-Config)
    Write-Host ''
    Write-Host '=== AT+EXIT=1 (leave command mode) ===' -ForegroundColor Cyan
    $r = Ask 'AT+EXIT=1'
    Write-Host ("  ->  " + $r)
    Start-Sleep -Seconds 1
    $chk = Ask 'AT+VER?'
    if ($chk -match 'OK') {
        Write-Host '  still answering AT -> NOT in data mode' -ForegroundColor Yellow
    } else {
        Write-Host '  AT silent -> module is now in TRANSPARENT DATA mode' -ForegroundColor Green
    }
}
elseif ($Probe) {
    Write-Host '=== disconnecting command layer, switching to transparent probing ==='
    Close-Port
    Close-Port
    Run-Probe
    exit
}
elseif ($Full) {
    if (-not (Show-Config)) { Close-Port; exit 1 }
    Write-Host ''
    Write-Host ("=== setting UART to " + $Uart + " ===") -ForegroundColor Cyan
    Write-Host ("  ->  " + (Ask ("AT+UART=" + $Uart)))
    Start-Sleep -Milliseconds 400
    Write-Host ("  verify: " + (Ask 'AT+UART?'))
    Write-Host ''
    Write-Host '=== AT+EXIT=1 ===' -ForegroundColor Cyan
    Write-Host ("  ->  " + (Ask 'AT+EXIT=1'))
    Start-Sleep -Seconds 1
    Write-Host ''
    Close-Port
    Run-Probe
    exit
}
else {
    Write-Host ''
    Write-Host 'usage:'
    Write-Host '  -ListConfig | -SetUart | -ToDataMode | -Probe | -Full'
    Write-Host '  -Uart 19200,8,1,Even'
}

Close-Port
Write-Host ''
Write-Host 'done'
