# Modbus RTU probe sweep: baud x parity x stopbits x station. Read-only (FC03/FC04).
param(
    [string]$PortName = 'COM8',
    [int[]]$Bauds = @(9600, 19200, 4800, 38400),
    [string[]]$Parities = @('None', 'Even', 'Odd'),
    [string[]]$Stops = @('One', 'Two'),
    [int[]]$Stations = @(1, 2, 3, 4, 5, 6, 7, 8),
    [int]$TimeoutMs = 250
)
$ErrorActionPreference = 'Continue'

function Crc16([byte[]]$d, [int]$len) {
    $crc = 0xFFFF
    for ($i = 0; $i -lt $len; $i++) {
        $crc = $crc -bxor $d[$i]
        for ($j = 0; $j -lt 8; $j++) {
            if ($crc -band 1) { $crc = (($crc -shr 1) -bxor 0xA001) } else { $crc = ($crc -shr 1) }
        }
    }
    return $crc -band 0xFFFF
}

function Build-Rtu([int]$slave, [int]$fn, [int]$addr, [int]$count) {
    $b = New-Object 'System.Byte[]' 8
    $b[0] = [byte]$slave
    $b[1] = [byte]$fn
    $b[2] = [byte](($addr -shr 8) -band 0xFF)
    $b[3] = [byte]($addr -band 0xFF)
    $b[4] = [byte](($count -shr 8) -band 0xFF)
    $b[5] = [byte]($count -band 0xFF)
    $c = Crc16 $b 6
    $b[6] = [byte]($c -band 0xFF)
    $b[7] = [byte](($c -shr 8) -band 0xFF)
    return $b
}

function Check-RtuCrc([byte[]]$r) {
    if ($null -eq $r -or $r.Length -lt 4) { return $false }
    $c = Crc16 $r ($r.Length - 2)
    return ((($r[$r.Length - 2]) -bor (($r[$r.Length - 1]) -shl 8)) -eq $c)
}

$pMap = @{ 'None' = [System.IO.Ports.Parity]::None; 'Even' = [System.IO.Ports.Parity]::Even; 'Odd' = [System.IO.Ports.Parity]::Odd }
$sMap = @{ 'One' = [System.IO.Ports.StopBits]::One; 'Two' = [System.IO.Ports.StopBits]::Two }

Write-Host ("=== MODBUS RTU sweep on " + $PortName + " ===")
Write-Host ("    bauds  : " + ($Bauds -join ', '))
Write-Host ("    parity : " + ($Parities -join ', '))
Write-Host ("    stops  : " + ($Stops -join ', '))
Write-Host ("    slaves : " + ($Stations -join ', '))
Write-Host ''

$hits = @()
$noise = 0

foreach ($baud in $Bauds) {
  foreach ($pn in $Parities) {
    foreach ($sn in $Stops) {
      $sp = $null
      try {
          $sp = New-Object System.IO.Ports.SerialPort($PortName, $baud, $pMap[$pn], 8, $sMap[$sn])
          $sp.ReadTimeout = $TimeoutMs
          $sp.WriteTimeout = 500
          $sp.DtrEnable = $true
          $sp.RtsEnable = $true
          $sp.Open()
      } catch { if ($sp) { $sp.Dispose() }; continue }

      foreach ($st in $Stations) {
        foreach ($fn in @(3, 4)) {
          $frame = Build-Rtu $st $fn 0 1
          try { $sp.DiscardInBuffer() } catch {}
          try { $sp.Write($frame, 0, $frame.Length) } catch { break }
          Start-Sleep -Milliseconds 60
          $buf = New-Object 'System.Byte[]' 64
          $n = 0
          try { $n = $sp.Read($buf, 0, 64) } catch { $n = 0 }
          if ($n -le 0) { continue }
          $arr = New-Object 'System.Byte[]' $n
          [Array]::Copy($buf, $arr, $n)
          $hex = (($arr) | ForEach-Object { $_.ToString('X2') }) -join ' '
          $ok = Check-RtuCrc $arr
          if ($ok) {
              $val = ''
              if ($fn -eq 3 -and $arr.Length -ge 7) {
                  $bc = $arr[2]
                  if ($bc -ge 2) { $val = ' reg=' + ([int]$arr[3] + 256 * [int]$arr[4]) }
              }
              Write-Host ("  *** RTU OK  " + $baud + "/" + $pn + "/" + $sn + "  slave=" + $st + " fn=" + $fn + $val)
              Write-Host ("      raw: " + $hex)
              $hits += [pscustomobject]@{ Baud = $baud; Parity = $pn; Stop = $sn; Slave = $st; Fn = $fn; Raw = $hex }
          } else {
              $noise++
              if ($noise -le 15) { Write-Host ("  raw " + $baud + "/" + $pn + "/" + $sn + " slave=" + $st + " fn=" + $fn + " n=" + $n + " : " + $hex) }
          }
        }
      }
      try { $sp.Close() } catch {}
      $sp.Dispose()
    }
  }
}

Write-Host ''
Write-Host '=== SUMMARY ==='
if ($hits.Count -gt 0) { $hits | Format-Table -AutoSize } else { Write-Host '  No valid Modbus RTU reply.' }
Write-Host ("  non-CRC byte groups seen: " + $noise)
