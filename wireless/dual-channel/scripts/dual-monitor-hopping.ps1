# ============================================================
#  双设备监控（分频版）—— 彻底避免串扰
#
#  频率分配：
#    485 炉子   : index 400 = 490.110 MHz
#    AG-1305    : index 390 = 488.110 MHz
#
#  近端模块 (COM9) 在两者之间切换：
#    切 400 -> 读炉子 -> 切 390 -> 读 AG-1305 -> 循环
#
#  每次切换要进出配置模式，约 5 秒，所以一轮约 10~12 秒
# ============================================================
param(
    [string]$ComPort = 'COM9',
    [int]$BaudRate = 19200,
    [int]$FurnaceChannel = 400,
    [int]$AgChannel = 390,
    [int]$FurnaceAddr = 1,
    [int]$Cycles = 20,
    [string]$OutputPath = ''
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not $OutputPath) {
    $OutputPath = Join-Path 'C:\Users\endmin\Documents\Deepseek\scripts' ('dual-hopping-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv')
}
$opsLog = $OutputPath + '.ops.log'

function OpsLog([string]$m) {
    try { Add-Content -LiteralPath $opsLog -Encoding UTF8 -Value ((Get-Date).ToString('HH:mm:ss.fff') + '  ' + $m) } catch {}
}
function Drain($sp, [int]$ms, [int]$quiet = 350) {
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
function Asc([byte[]]$b) { return (-join ($b | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })) }
function Crc16([byte[]]$d) {
    $c = 0xFFFF
    foreach ($o in $d) {
        $c = $c -bxor $o
        for ($b=0; $b -lt 8; $b++) { $l = $c -band 1; $c = $c -shr 1; if ($l) { $c = $c -bxor 0xA001 } }
    }
    return $c -band 0xFFFF
}
function S16([int]$v) { if ($v -gt 32767) { return ($v - 65536) }; return $v }

# 打开串口 + 切频 + 退配置模式 + 关串口
function SwitchChannel([int]$idx) {
    try {
        $sp = New-Object System.IO.Ports.SerialPort($ComPort, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp.ReadTimeout = 600; $sp.WriteTimeout = 800
        $sp.DtrEnable = $true; $sp.RtsEnable = $true
        $sp.Open()
        Start-Sleep -Milliseconds 1100
        $e = [System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
        try { $sp.DiscardInBuffer() } catch {}
        $sp.Write($e, 0, $e.Length)
        Start-Sleep -Milliseconds 1400
        [void](Drain $sp 1000)
        $b = [System.Text.Encoding]::ASCII.GetBytes("AT+FREQ=$idx`r`n")
        $sp.Write($b, 0, $b.Length)
        Start-Sleep -Milliseconds 1000
        [void](Drain $sp 900)
        $x = [System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
        $sp.Write($x, 0, $x.Length)
        Start-Sleep -Milliseconds 800
        [void](Drain $sp 500)
        $sp.Close(); $sp.Dispose()
        OpsLog ("[SWITCH] -> index $idx")
        return $true
    } catch {
        OpsLog ("[SWITCH] index $idx 失败: " + $_.Exception.Message)
        return $false
    }
}

function ReadFurnace() {
    $cs = (0 * 256 + 0x52 + $FurnaceAddr) -band 0xFFFF
    $f = [byte[]]([byte](0x80+$FurnaceAddr),[byte](0x80+$FurnaceAddr),[byte]0x52,[byte]0x00,0,0,[byte]($cs -band 0xFF),[byte](($cs -shr 8) -band 0xFF))
    try {
        $sp = New-Object System.IO.Ports.SerialPort($ComPort, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp.ReadTimeout = 800; $sp.WriteTimeout = 1000
        $sp.DtrEnable = $true; $sp.RtsEnable = $true
        $sp.Open()
        Start-Sleep -Milliseconds 500
        $res = $null
        for ($t = 1; $t -le 3; $t++) {
            try { $sp.DiscardInBuffer() } catch {}
            $sp.Write($f, 0, $f.Length)
            $rx = Drain $sp 2500 350
            for ($o = 0; $o -le ($rx.Length - 10); $o++) {
                $pv = [int]$rx[$o] + 256*[int]$rx[$o+1]
                $sv = [int]$rx[$o+2] + 256*[int]$rx[$o+3]
                $mv = [int]$rx[$o+4]; $st = [int]$rx[$o+5]
                $dat = [int]$rx[$o+6] + 256*[int]$rx[$o+7]
                $crc = [int]$rx[$o+8] + 256*[int]$rx[$o+9]
                if ((($pv+$sv+$mv+$st*256+$dat+$FurnaceAddr) -band 0xFFFF) -eq $crc) {
                    if ($pv -ge 0 -and $pv -le 20000) {
                        $res = [pscustomobject]@{ PV=$pv; SV=$sv; MV=$mv; ST=$st; DATA=(S16 $dat) }
                        break
                    }
                }
            }
            if ($null -ne $res) { break }
            Start-Sleep -Milliseconds 250
        }
        $sp.Close(); $sp.Dispose()
        if ($res) { OpsLog ("[OK] 炉子 PV=" + $res.PV) } else { OpsLog '[XX] 炉子无应答' }
        return $res
    } catch { OpsLog ('[XX] 炉子异常: ' + $_.Exception.Message); return $null }
}

function ReadAg1305() {
    $body = @(1, 0x41); $cb = Crc16 ([byte[]]$body)
    $req = [byte[]]$body + [byte[]](($cb -band 0xFF), (($cb -shr 8) -band 0xFF))
    $tagOffsets = 2,5,8,11,14,17,20,23,26,28,30,32,35
    try {
        $sp = New-Object System.IO.Ports.SerialPort($ComPort, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp.ReadTimeout = 800; $sp.WriteTimeout = 1000
        $sp.DtrEnable = $true; $sp.RtsEnable = $true
        $sp.Open()
        Start-Sleep -Milliseconds 500
        $res = $null
        for ($t = 1; $t -le 3; $t++) {
            try { $sp.DiscardInBuffer() } catch {}
            $sp.Write($req, 0, $req.Length)
            $rx = Drain $sp 2500 350
            for ($o = 0; $o -le ($rx.Length - 40); $o++) {
                if ($rx[$o] -ne 1 -or $rx[$o+1] -ne 0x41) { continue }
                $fr = $rx[$o..($o+39)]
                if ((Crc16 ($fr[0..37])) -ne ($fr[38] + 256*$fr[39])) { continue }
                $tags = -join ($tagOffsets | ForEach-Object { [char]$fr[$_] })
                if ($tags -cne 'WRorpSsVIiXTL') { continue }
                $res = [pscustomobject]@{
                    RFOn=[bool]($fr[27] -band 8); Auto=[bool]($fr[29] -band 8)
                    SetW=($fr[9]*256+$fr[10])/10.0; FwdW=($fr[3]*256+$fr[4])/10.0
                    RefW=($fr[6]*256+$fr[7])/10.0; T=($fr[33]*256+$fr[34])/100.0
                    L=($fr[36]*256+$fr[37])/100.0; Fault=$fr[31]
                }
                break
            }
            if ($null -ne $res) { break }
            Start-Sleep -Milliseconds 250
        }
        $sp.Close(); $sp.Dispose()
        if ($res) { OpsLog ("[OK] AG1305 RF=" + $res.RFOn + " SetW=" + $res.SetW) } else { OpsLog '[XX] AG1305 无应答' }
        return $res
    } catch { OpsLog ('[XX] AG1305 异常: ' + $_.Exception.Message); return $null }
}

Write-Host ('双设备监控（分频）  连 ' + $Cycles + ' 轮')
Write-Host ('  炉子频道 index ' + $FurnaceChannel + '    AG-1305 频道 index ' + $AgChannel)
Write-Host ('  输出: ' + $OutputPath)
Write-Host ''
Write-Host '轮  时间       炉子PV(°C)  SV   MV   RF   Fwd(W) Ref(W) SetW  T/L          Fault'
Write-Host '--  ---------  ----------  ---  ---  ---  ------ ------ ----  -----------  -----'

$recs = New-Object System.Collections.Generic.List[object]
$fmiss = 0; $amiss = 0
try {
    for ($i = 1; $i -le $Cycles; $i++) {
        $t0 = Get-Date

        [void](SwitchChannel $FurnaceChannel)
        $fu = ReadFurnace
        if ($null -eq $fu) { $fmiss++ }

        [void](SwitchChannel $AgChannel)
        $ag = ReadAg1305
        if ($null -eq $ag) { $amiss++ }

        $pvC = $null
        if ($fu) { $pvC = [math]::Round($fu.PV/10.0, 1) }
        $rfTxt = '--'
        if ($ag) { if ($ag.RFOn) { $rfTxt = 'ON' } else { $rfTxt = 'off' } }
        $tl = '--'
        if ($ag) { $tl = ('' + $ag.T + '/' + $ag.L) }

        $line = ('{0,2}  {1}  {2,10}  {3,3}  {4,3}  {5,3}  {6,6}  {7,6}  {8,4}  {9,11}  {10,5}' -f `
            $i, $t0.ToString('HH:mm:ss'),
            $(if ($null -ne $pvC) { $pvC } else { '--' }),
            $(if ($fu) { $fu.SV } else { '--' }),
            $(if ($fu) { $fu.MV } else { '--' }),
            $rfTxt,
            $(if ($ag) { $ag.FwdW } else { '--' }),
            $(if ($ag) { $ag.RefW } else { '--' }),
            $(if ($ag) { $ag.SetW } else { '--' }),
            $tl,
            $(if ($ag) { $ag.Fault } else { '--' }))
        Write-Host $line

        $recs.Add([pscustomobject]@{
            n = $i; time = $t0.ToString('HH:mm:ss')
            furnace_ok = ($null -ne $fu); furnace_pv_c = $pvC
            furnace_sv = $(if ($fu) { $fu.SV } else { $null })
            furnace_mv = $(if ($fu) { $fu.MV } else { $null })
            ag_ok = ($null -ne $ag); ag_rf_on = $(if ($ag) { $ag.RFOn } else { $null })
            ag_fwd_w = $(if ($ag) { $ag.FwdW } else { $null })
            ag_ref_w = $(if ($ag) { $ag.RefW } else { $null })
            ag_set_w = $(if ($ag) { $ag.SetW } else { $null })
            ag_t = $(if ($ag) { $ag.T } else { $null })
            ag_l = $(if ($ag) { $ag.L } else { $null })
            ag_fault = $(if ($ag) { $ag.Fault } else { $null })
        })
    }
}
finally {
    if ($recs.Count -gt 0) { $recs | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8 }
    OpsLog ('[CLOSE] ' + $recs.Count + ' 轮, 炉子丢包 ' + $fmiss + ', AG1305 丢包 ' + $amiss)
    Write-Host ''
    Write-Host ('完成 ' + $recs.Count + ' 轮   炉子丢包 ' + $fmiss + '   AG-1305 丢包 ' + $amiss)
    Write-Host ('数据: ' + $OutputPath)
}
