# Full AIBUS sweep: baud x parity x address. Read-only (param 0x00).
param(
    [string]$PortName = 'COM8',
    [int[]]$Bauds = @(19200, 9600, 4800, 38400, 57600, 115200),
    [string[]]$Parities = @('None', 'Even', 'Odd'),
    [int[]]$Addrs = @(1, 0, 2, 3, 5)
)
$ErrorActionPreference = 'Continue'

function Build-Read([int]$a, [int]$code) {
    $cs = ($code * 256 + 0x52 + $a) -band 0xFFFF
    return [byte[]]([byte](0x80 + $a), [byte](0x80 + $a), [byte]0x52, [byte]$code, 0, 0, [byte]($cs -band 0xFF), [byte](($cs -shr 8) -band 0xFF))
}
function Decode([byte[]]$r, [int]$a) {
    if ($null -eq $r -or $r.Length -lt 10) { return $null }
    for ($o = 0; $o -le ($r.Length - 10); $o++) {
        $pv = [int]$r[$o] + 256 * [int]$r[$o + 1]
        $sv = [int]$r[$o + 2] + 256 * [int]$r[$o + 3]
        $mv = [int]$r[$o + 4]; $st = [int]$r[$o + 5]
        $dat = [int]$r[$o + 6] + 256 * [int]$r[$o + 7]
        $crc = [int]$r[$o + 8] + 256 * [int]$r[$o + 9]
        if ((($pv + $sv + $mv + $st * 256 + $dat + $a) -band 0xFFFF) -eq $crc) {
            return [pscustomobject]@{ PV = $pv; SV = $sv; MV = $mv; ST = $st; DATA = $dat; Off = $o }
        }
    }
    return $null
}

$pMap = @{ 'None' = [System.IO.Ports.Parity]::None; 'Even' = [System.IO.Ports.Parity]::Even; 'Odd' = [System.IO.Ports.Parity]::Odd }
$stop1 = [System.IO.Ports.StopBits]::One

Write-Host ("=== FULL SWEEP on " + $PortName + " ===")
Write-Host ("    bauds: " + ($Bauds -join ', '))
Write-Host ("    parity: " + ($Parities -join ', '))
Write-Host ("    addrs: " + ($Addrs -join ', '))
Write-Host ''

$hits = @()
$rawSeen = @()

foreach ($baud in $Bauds) {
    foreach ($pn in $Parities) {
        $sp = $null
        try {
            $sp = New-Object System.IO.Ports.SerialPort($PortName, $baud, $pMap[$pn], 8, $stop1)
            $sp.ReadTimeout = 250
            $sp.WriteTimeout = 500
            $sp.DtrEnable = $true
            $sp.RtsEnable = $true
            $sp.Open()
        } catch {
            Write-Host ("  " + $baud + "/" + $pn + "  OPEN FAIL")
            if ($sp) { $sp.Dispose() }
            continue
        }

        foreach ($addr in $Addrs) {
            $frame = Build-Read $addr 0x00
            try { $sp.DiscardInBuffer() } catch {}
            try { $sp.Write($frame, 0, $frame.Length) } catch { break }
            Start-Sleep -Milliseconds 70
            $buf = New-Object 'System.Byte[]' 64
            $n = 0
            try { $n = $sp.Read($buf, 0, 64) } catch { $n = 0 }
            if ($n -le 0) { continue }
            $arr = New-Object 'System.Byte[]' $n
            [Array]::Copy($buf, $arr, $n)
            $hex = (($arr) | ForEach-Object { $_.ToString('X2') }) -join ' '
            $d = Decode $arr $addr
            if ($null -ne $d) {
                Write-Host ("  *** VALID  " + $baud + "/" + $pn + "  addr=" + $addr + "  PV=" + $d.PV + " SV=" + $d.SV + " MV=" + $d.MV + " ST=0x" + $d.ST.ToString('X2') + " DATA=" + $d.DATA)
                Write-Host ("      raw: " + $hex)
                $hits += [pscustomobject]@{ Baud = $baud; Parity = $pn; Addr = $addr; PV = $d.PV; SV = $d.SV; MV = $d.MV; ST = $d.ST }
            } else {
                $allFF = ($arr | Where-Object { $_ -ne 0xFF }).Count -eq 0
                $tag = if ($allFF) { 'all-FF' } else { 'noise' }
                if ($rawSeen.Count -lt 25) {
                    Write-Host ("  raw " + $baud + "/" + $pn + " addr=" + $addr + " n=" + $n + " [" + $tag + "] " + $hex)
                    $rawSeen += ("$baud/$pn/addr$addr n=$n [$tag] $hex")
                }
            }
        }
        try { $sp.Close() } catch {}
        $sp.Dispose()
    }
}

Write-Host ''
Write-Host '=== SUMMARY ==='
if ($hits.Count -gt 0) { $hits | Format-Table -AutoSize } else { Write-Host '  No valid AIBUS reply on any baud/parity/address combination.' }
