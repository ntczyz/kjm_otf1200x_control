# ============================================================
#  AG-1305 20-50W 正弦循环批处理（重写版）
#  每组：锁定匹配 -> 40W起辉 -> 切自动 -> 正弦60s -> 关射频确认 -> 回20W
#  单组失败继续跑，连续失败达上限才停止（电源状态仅提示）
# ============================================================
param(
    [int]$GroupCount = 50,
    [string]$ComPort = 'COM9',
    [int]$IgniteW = 40,
    [double]$IgniteSeconds = 12,
    [double]$SineSeconds = 60,
    [int]$RestSeconds = 5,
    [bool]$RequireSpike = $false,
    [int]$MaxConsecutiveFailures = 3,
    [string]$Tag = ''
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms

if (-not $Tag) { $Tag = Get-Date -Format 'yyyyMMdd-HHmmss' }
$outDir = 'C:\Users\endmin\Documents\Deepseek\scripts\batch-' + $Tag
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$runner = 'C:\Users\endmin\Documents\Deepseek\scripts\ag1305-ignite-sine.ps1'
$journal = Join-Path $outDir 'journal.jsonl'
$summaryPath = Join-Path $outDir 'summary.json'

function Get-Power {
    $pw = [System.Windows.Forms.SystemInformation]::PowerStatus
    return [pscustomobject]@{
        AC = ($pw.PowerLineStatus -eq 'Online')
        Pct = [math]::Round($pw.BatteryLifePercent * 100)
    }
}

# ---------- 启动前电源状态（仅提示，不阻止运行） ----------
$p0 = Get-Power
Write-Host ('电源状态: 交流=' + $p0.AC + '  电量=' + $p0.Pct + '%   (仅提示)')
Write-Host '!! 本机供电线不要动 —— 脚本全程不涉及任何供电操作' -ForegroundColor Yellow

Write-Host ('=== 批处理开始: ' + $GroupCount + ' 组  输出 ' + $outDir + ' ===')
Write-Host ('    起辉: ' + $IgniteW + 'W 保持 ' + $IgniteSeconds + 's  要求反射突变=' + $RequireSpike)

$results = New-Object System.Collections.Generic.List[object]
$t0 = Get-Date
$failed = $false
$consecutiveFail = 0

for ($g = 1; $g -le $GroupCount; $g++) {
    # ---------- 每组前读取电源状态（仅提示，不中断） ----------
    $pg = Get-Power
    if (-not $pg.AC) { Write-Host ('提示: 当前为电池供电，电量 ' + $pg.Pct + '%') -ForegroundColor Yellow }

    $csv = Join-Path $outDir ('group-{0:D2}.csv' -f $g)
    Write-Host ''
    Write-Host ('---------- 组 ' + $g + ' / ' + $GroupCount + '   (电量 ' + $pg.Pct + '%) ----------')
    $gsw = [Diagnostics.Stopwatch]::StartNew()
    $splat = @{
        ComPort       = $ComPort
        IgniteW       = $IgniteW
        IgniteSeconds = $IgniteSeconds
        DurationSec   = $SineSeconds
        OutputPath    = $csv
        AbortOnAcLoss = $true
        MinBatteryPct = 20
    }
    if ($RequireSpike) { $splat['RequireIgnitionSpike'] = $true }
    $ErrorActionPreference = 'Continue'
    try { & $runner @splat *>&1 | Out-Null } catch { Write-Host ('  起辉脚本异常: ' + $_.Exception.Message) -ForegroundColor Red }
    $gsw.Stop()

    $outcome = 'unknown'
    $rfOff = $false
    $resPath = $csv + '.result.json'
    if (Test-Path $resPath) {
        try {
            $rj = Get-Content $resPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $outcome = $rj.outcome
            $rfOff = [bool]$rj.rf_off_verified
        } catch { $outcome = 'result_parse_error' }
    } else { $outcome = 'no_result_file' }

    $rows = @()
    if (Test-Path $csv) { $rows = @(Import-Csv $csv) }
    $wave = @($rows | Where-Object { $_.phase -in @('sine','ignite','retune') })
    $peakFwd = 0.0; $peakRef = 0.0
    if ($wave.Count -gt 0) {
        $peakFwd = [double](($wave | Measure-Object -Property fwd_w -Maximum).Maximum)
        $peakRef = [double](($wave | Measure-Object -Property ref_w -Maximum).Maximum)
    }
    $tFirst = $null; $lFirst = $null; $tLast = $null; $lLast = $null
    if ($rows.Count -gt 0) {
        $tFirst = $rows[0].T_pct; $lFirst = $rows[0].L_pct
        $tLast = $rows[-1].T_pct; $lLast = $rows[-1].L_pct
    }

    $rec = [pscustomobject]@{
        group = $g
        outcome = $outcome
        rf_off_verified = $rfOff
        group_seconds = [math]::Round($gsw.Elapsed.TotalSeconds, 1)
        samples = $rows.Count
        wave_samples = $wave.Count
        peak_forward_w = $peakFwd
        peak_reflected_w = $peakRef
        t_first = $tFirst; l_first = $lFirst
        t_last = $tLast; l_last = $lLast
        battery_pct = $pg.Pct
        csv = (Split-Path $csv -Leaf)
    }
    $results.Add($rec)
    Add-Content -LiteralPath $journal -Encoding UTF8 -Value ($rec | ConvertTo-Json -Compress)

    Write-Host ('  结果=' + $outcome + '  射频关闭=' + $rfOff + '  ' + $rec.group_seconds + 's  采样=' + $rows.Count + '  峰值正向=' + $peakFwd + 'W  峰值反射=' + $peakRef + 'W')

    if ($outcome -ne 'wave_completed' -or -not $rfOff) {
        $consecutiveFail++
        Write-Host ('  !! 组 ' + $g + ' 异常 (' + $consecutiveFail + '/' + $MaxConsecutiveFailures + ')') -ForegroundColor Red
        if ($consecutiveFail -ge $MaxConsecutiveFailures) {
            Write-Host ('  连续 ' + $consecutiveFail + ' 组失败，停止批处理') -ForegroundColor Red
            $failed = $true
            break
        }
        Start-Sleep -Seconds 3
        continue
    } else {
        $consecutiveFail = 0
    }
    if ($g -lt $GroupCount) { Start-Sleep -Seconds $RestSeconds }
}

$totalMin = [math]::Round(((Get-Date) - $t0).TotalMinutes, 1)
$done = $results.Count
$okAll = @($results | Where-Object { $_.outcome -eq 'wave_completed' -and $_.rf_off_verified }).Count
$peakRefAll = 0.0; $peakFwdAll = 0.0
foreach ($r in $results) {
    if ($r.peak_reflected_w -gt $peakRefAll) { $peakRefAll = $r.peak_reflected_w }
    if ($r.peak_forward_w -gt $peakFwdAll) { $peakFwdAll = $r.peak_forward_w }
}

$summary = [pscustomobject]@{
    tag = $Tag
    requested_groups = $GroupCount
    groups_completed = $done
    groups_ok = $okAll
    stopped_early = $failed
    total_minutes = $totalMin
    peak_forward_w = $peakFwdAll
    peak_reflected_w = $peakRefAll
    all_rf_off_verified = (@($results | Where-Object { -not $_.rf_off_verified }).Count -eq 0)
    results = $results
}
$summary | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $summaryPath -Encoding UTF8

Write-Host ''
Write-Host '=== 批处理汇总 ==='
Write-Host ('  完成组数   : ' + $done + ' / ' + $GroupCount)
Write-Host ('  成功组数   : ' + $okAll)
Write-Host ('  提前停止   : ' + $failed)
Write-Host ('  总耗时     : ' + $totalMin + ' 分钟')
Write-Host ('  峰值正向   : ' + $peakFwdAll + ' W')
Write-Host ('  峰值反射   : ' + $peakRefAll + ' W')
Write-Host ('  射频全确认 : ' + $summary.all_rf_off_verified)
Write-Host ('  汇总文件   : ' + $summaryPath)
