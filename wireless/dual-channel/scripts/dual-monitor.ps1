# ============================================================
#  双设备监控：485 管式炉（宇电 AIBUS） + 232 射频源（AG-1305）
#  同一 COM9 无线链路，分时轮询避免串扰
#
#  串扰机制与对策：
#    机制1 无线广播：三个模块同为 addr=1/490.110/19.2，任何模块发，所有模块都收
#          -> 对策：每台设备只应答自己的帧格式；解析时做严格校验（CRC + 帧型 + 长度）
#    机制2 RS485 切换毛刺：回包前后常带 1~2 个 0x00
#          -> 对策：扫描 CRC 有效的 10 字节窗口，而不是取固定偏移
#    机制3 回包互撞：若两台设备的帧同时在空中，回包会重叠
#          -> 对策：严格分时——问一台、等它回完、静默 120ms、再问下一台
#    机制4 错误帧透传：射频源收到 AIBUS 帧会产生噪声回包
#          -> 对策：只接受 CRC 通过且帧型匹配的包，其余丢弃并记录
# ============================================================
param(
    [string]$ComPort = 'COM9',
    [int]$BaudRate = 19200,
    [int]$FurnaceAddr = 1,
    [int]$Rows = 60,
    [int]$IntervalMs = 500,
    [string]$OutputPath = ''
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not $OutputPath) {
    $OutputPath = Join-Path 'C:\Users\endmin\Documents\Deepseek\scripts' ('dual-monitor-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv')
}
$opsLog = $OutputPath + '.ops.log'

function OpsLog([string]$m) {
    try { Add-Content -LiteralPath $opsLog -Encoding UTF8 -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff') + '  ' + $m) } catch {}
}
function Get-Crc16([byte[]]$d) {
    $c = 0xFFFF
    foreach ($o in $d) {
        $c = $c -bxor $o
        for ($b=0; $b -lt 8; $b++) { $l = $c -band 1; $c = $c -shr 1; if ($l) { $c = $c -bxor 0xA001 } }
    }
    return $c -band 0xFFFF
}
function Drain($sp, [int]$ms, [int]$quiet = 300) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $acc = New-Object System.Collections.Generic.List[byte]
    $last = 0
    while ($sw.ElapsedMilliseconds -lt $ms) {
        $buf = New-Object 'System.Byte[]' 256
        $n = 0
        try { $n = $sp.Read($buf, 0, 256) } catch { $n = 0 }
        if ($n -gt 0) { for ($i=0; $i -lt $n; $i++) { $acc.Add($buf[$i]) }; $last = $sw.ElapsedMilliseconds }
        else { if ($acc.Count -gt 0 -and ($sw.ElapsedMilliseconds - $last) -gt $quiet) { break }; Start-Sleep -Milliseconds 6 }
    }
    return ,$acc.ToArray()
}
function Hexs([byte[]]$b) { return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }
function S16([int]$v) { if ($v -gt 32767) { return ($v - 65536) }; return $v }

# ---------- 宇电 AIBUS：扫描 CRC 有效的 10 字节窗口 ----------
function Read-Furnace($sp) {
    $cs = (0 * 256 + 0x52 + $FurnaceAddr) -band 0xFFFF
    $f = [byte[]]([byte](0x80+$FurnaceAddr),[byte](0x80+$FurnaceAddr),[byte]0x52,[byte]0x00,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
    for ($try = 1; $try -le 3; $try++) {
        try { $sp.DiscardInBuffer() } catch {}
        OpsLog ("[TX] AIBUS           " + (Hexs $f))
        $sp.Write($f, 0, $f.Length)
        $rx = Drain $sp 2500 300
        if ($rx.Length -eq 0) { OpsLog "[RX] AIBUS           无响应"; Start-Sleep -Milliseconds 250; continue }
        OpsLog ("[RX] AIBUS           n=" + $rx.Length + "  " + (Hexs $rx))
        # 扫描所有 10 字节窗口，返回第一个 CRC 通过且 PV 合理的
        for ($o = 0; $o -le ($rx.Length - 10); $o++) {
            $pv = [int]$rx[$o] + 256*[int]$rx[$o+1]
            $sv = [int]$rx[$o+2] + 256*[int]$rx[$o+3]
            $mv = [int]$rx[$o+4]; $st = [int]$rx[$o+5]
            $dat = [int]$rx[$o+6] + 256*[int]$rx[$o+7]
            $crc = [int]$rx[$o+8] + 256*[int]$rx[$o+9]
            if ((($pv+$sv+$mv+$st*256+$dat+$FurnaceAddr) -band 0xFFFF) -eq $crc) {
                if ($pv -ge 0 -and $pv -le 20000) {
                    OpsLog ("[OK] AIBUS           PV=" + $pv + " SV=" + $sv + " MV=" + $mv + " ST=0x" + $st.ToString('X2'))
                    return [pscustomobject]@{ PV=$pv; SV=$sv; MV=$mv; ST=$st; DATA=(S16 $dat) }
                } else {
                    OpsLog ("[XX] AIBUS           PV 越界 (" + $pv + ")，判定为串扰，丢弃")
                }
            }
        }
        OpsLog "[XX] AIBUS           无 CRC 有效窗口（串扰/半帧），重试"
        Start-Sleep -Milliseconds 250
    }
    return $null
}

# ---------- AG-1305：40 字节，帧头 01 41，标签 WRorpSsVIiXTL ----------
function Read-Ag1305($sp) {
    $body = @(1, 0x41); $c = Get-Crc16 ([byte[]]$body)
    $req = [byte[]]$body + [byte[]](($c -band 0xFF), (($c -shr 8) -band 0xFF))
    $tagOffsets = 2,5,8,11,14,17,20,23,26,28,30,32,35
    for ($try = 1; $try -le 3; $try++) {
        try { $sp.DiscardInBuffer() } catch {}
        OpsLog ("[TX] AG1305          " + (Hexs $req))
        $sp.Write($req, 0, $req.Length)
        $rx = Drain $sp 2500 300
        if ($rx.Length -eq 0) { OpsLog "[RX] AG1305          无响应"; Start-Sleep -Milliseconds 250; continue }
        OpsLog ("[RX] AG1305          n=" + $rx.Length + "  " + (Hexs $rx))
        for ($o = 0; $o -le ($rx.Length - 40); $o++) {
            if ($rx[$o] -ne 1 -or $rx[$o+1] -ne 0x41) { continue }
            $frame = $rx[$o..($o+39)]
            if ((Get-Crc16 ($frame[0..37])) -ne ($frame[38] + 256*$frame[39])) { continue }
            $tags = -join ($tagOffsets | ForEach-Object { [char]$frame[$_] })
            if ($tags -cne 'WRorpSsVIiXTL') {
                OpsLog ("[XX] AG1305          标签不符 (" + $tags + ")，判定为串扰，丢弃")
                continue
            }
            $res = [pscustomobject]@{
                RFOn = [bool]($frame[27] -band 8)
                Interlock = [bool](($frame[27] -band 6) -ne 0)
                Auto = [bool]($frame[29] -band 8)
                SetW = ($frame[9]*256 + $frame[10]) / 10.0
                FwdW = ($frame[3]*256 + $frame[4]) / 10.0
                RefW = ($frame[6]*256 + $frame[7]) / 10.0
                T = ($frame[33]*256 + $frame[34]) / 100.0
                L = ($frame[36]*256 + $frame[37]) / 100.0
                Fault = $frame[31]
            }
            OpsLog ("[OK] AG1305          RF=" + $res.RFOn + " SetW=" + $res.SetW + " Fwd=" + $res.FwdW + " Ref=" + $res.RefW + " Fault=" + $res.Fault)
            return $res
        }
        OpsLog "[XX] AG1305          无 CRC 有效帧，重试"
        Start-Sleep -Milliseconds 250
    }
    return $null
}

$sp = New-Object System.IO.Ports.SerialPort($ComPort, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 600; $sp.WriteTimeout = 1000
$sp.DtrEnable = $true; $sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ('打开 ' + $ComPort + ' 失败: ' + $_.Exception.Message); exit 1 }
OpsLog ('[OPEN] ' + $ComPort + ' ' + $BaudRate + ' 8N1')
Start-Sleep -Milliseconds 400

Write-Host ('双设备监控  端口=' + $ComPort + '  炉子地址=' + $FurnaceAddr + '  轮询 ' + $Rows + ' 轮')
Write-Host ('输出: ' + $OutputPath)
Write-Host ''
Write-Host ('轮  时间       炉子PV(°C)  炉子SV  炉子MV  炉子ST   RF  Fwd(W)  Ref(W)  SetW  T/L           Fault  丢包')
Write-Host ('--  ---------  ----------  ------  ------  ------  ---  ------  ------  ----  ------------  -----  ----')

$records = New-Object System.Collections.Generic.List[object]
$missF = 0; $missA = 0
try {
    for ($i = 1; $i -le $Rows; $i++) {
        $t0 = Get-Date
        $fu = Read-Furnace $sp
        if ($null -eq $fu) { $missF++ }
        Start-Sleep -Milliseconds 150          # 分时静默，避免回包互撞
        $ag = Read-Ag1305 $sp
        if ($null -eq $ag) { $missA++ }

        $pvC = if ($fu) { [math]::Round($fu.PV/10.0, 1) } else { $null }
        $line = ('{0,2}  {1}  {2,10}  {3,6}  {4,6}  {5,6}  {6,3}  {7,6}  {8,6}  {9,4}  {10,12}  {11,5}  {12,4}' -f `
            $i, $t0.ToString('HH:mm:ss'),
            $(if ($null -ne $pvC) { $pvC } else { '--' }),
            $(if ($fu) { $fu.SV } else { '--' }),
            $(if ($fu) { $fu.MV } else { '--' }),
            $(if ($fu) { ('0x' + $fu.ST.ToString('X2')) } else { '--' }),
            $(if ($ag) { $(if ($ag.RFOn) { 'ON' } else { 'off' }) } else { '--' }),
            $(if ($ag) { $ag.FwdW } else { '--' }),
            $(if ($ag) { $ag.RefW } else { '--' }),
            $(if ($ag) { $ag.SetW } else { '--' }),
            $(if ($ag) { ($ag.T.ToString() + '/' + $ag.L.ToString()) } else { '--' }),
            $(if ($ag) { $ag.Fault } else { '--' }),
            $(if ($fu) { '' } else { 'F' }) + $(if ($ag) { '' } else { 'A' }))
        Write-Host $line

        $records.Add([pscustomobject]@{
            n = $i
            time = $t0.ToString('HH:mm:ss')
            furnace_ok = ($null -ne $fu)
            furnace_pv_c = $pvC
            furnace_sv = $(if ($fu) { $fu.SV } else { $null })
            furnace_mv = $(if ($fu) { $fu.MV } else { $null })
            furnace_st = $(if ($fu) { $fu.ST } else { $null })
            ag_ok = ($null -ne $ag)
            ag_rf_on = $(if ($ag) { $ag.RFOn } else { $null })
            ag_fwd_w = $(if ($ag) { $ag.FwdW } else { $null })
            ag_ref_w = $(if ($ag) { $ag.RefW } else { $null })
            ag_set_w = $(if ($ag) { $ag.SetW } else { $null })
            ag_t = $(if ($ag) { $ag.T } else { $null })
            ag_l = $(if ($ag) { $ag.L } else { $null })
            ag_fault = $(if ($ag) { $ag.Fault } else { $null })
        })
        Start-Sleep -Milliseconds $IntervalMs
    }
}
finally {
    OpsLog ('[CLOSE] 共 ' + $records.Count + ' 轮, 炉子丢包 ' + $missF + ', 射频源丢包 ' + $missA)
    try { $sp.Close() } catch {}
    try { $sp.Dispose() } catch {}
    if ($records.Count -gt 0) {
        $records | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8
    }
    Write-Host ''
    Write-Host ('完成 ' + $records.Count + ' 轮   炉子丢包 ' + $missF + '  射频源丢包 ' + $missA)
    Write-Host ('数据: ' + $OutputPath)
    Write-Host ('日志: ' + $opsLog)
}
