# Read-only AIBUS parameter sweep. Never writes.
# Reply: PV(2) SV(2) MV(1) STATUS(1) DATA(2) CRC(2), LE, no header.
# CRC = (PV + SV + MV + STATUS*256 + DATA + Addr) & 0xFFFF

param(
    [string]$PortName = 'COM6',
    [int]$Baud = 19200,
    [int]$Addr = 1,
    [string]$Framing = '8E1',
    [int]$From = 0x00,
    [int]$To = 0x56,
    [int]$GapMs = 30
)

$ErrorActionPreference = 'Continue'

function S16([int]$v) { if ($v -gt 32767) { return ($v - 65536) }; return $v }

function New-AibusRead([int]$a, [int]$code) {
    $cs = ($code * 256 + 0x52 + $a) -band 0xFFFF
    return [byte[]]([byte](0x80 + $a), [byte](0x80 + $a), [byte]0x52, [byte]$code, 0, 0, [byte]($cs -band 0xFF), [byte](($cs -shr 8) -band 0xFF))
}

function Decode-Aibus([byte[]]$r, [int]$a) {
    if ($null -eq $r -or $r.Length -lt 10) { return $null }
    for ($o = 0; $o -le ($r.Length - 10); $o++) {
        $pv = [int]$r[$o] + 256 * [int]$r[$o + 1]
        $sv = [int]$r[$o + 2] + 256 * [int]$r[$o + 3]
        $mv = [int]$r[$o + 4]
        $st = [int]$r[$o + 5]
        $dat = [int]$r[$o + 6] + 256 * [int]$r[$o + 7]
        $crc = [int]$r[$o + 8] + 256 * [int]$r[$o + 9]
        $calc = ($pv + $sv + $mv + $st * 256 + $dat + $a) -band 0xFFFF
        if ($calc -eq $crc) {
            return [pscustomobject]@{
                PVRaw = $pv; SVRaw = $sv; MV = [int](S16 $mv); Status = $st
                Data = [int](S16 $dat); DataRaw = $dat
            }
        }
    }
    return $null
}

$names = @{
    0x00 = 'PV/SV/MV/STATUS'; 0x01 = 'HIAL'; 0x02 = 'LoAL'; 0x03 = 'HdAL'; 0x04 = 'LdAL'
    0x05 = 'AHYS'; 0x06 = 'CtrL'; 0x07 = 'P'; 0x08 = 'I'; 0x09 = 'd'; 0x0A = 'CtI'
    0x0B = 'InP'; 0x0C = 'dPt'; 0x0D = 'ScL'; 0x0E = 'ScH'; 0x0F = 'ALP'; 0x10 = 'Scb'
    0x11 = 'oP1'; 0x12 = 'OPL'; 0x13 = 'OPH'; 0x14 = 'CF'; 0x15 = 'Model'; 0x16 = 'Addr'
    0x17 = 'FILt'; 0x18 = 'AMAn'; 0x19 = 'Loc'; 0x1A = 'MV(manual)'; 0x1B = 'Srun'
    0x1C = 'CHYS'; 0x1D = 'At'; 0x1E = 'SPL'; 0x1F = 'SPH'; 0x20 = 'Fru'; 0x21 = 'OHEF/OPH'
    0x22 = 'Act'; 0x23 = 'AdIS'; 0x24 = 'Aut'; 0x25 = 'P2'; 0x26 = 'I2'; 0x27 = 'd2'
    0x28 = 'CtI2'; 0x29 = 'Et'; 0x2A = 'SPr'; 0x2B = 'Pno'; 0x2C = 'PonP'; 0x2D = 'PAF'
    0x2E = 'STEP'; 0x2F = 'elapsed'; 0x30 = 'event out'; 0x31 = 'OPrt'; 0x32 = 'Strt'
    0x33 = 'SPSL'; 0x34 = 'SPSH'; 0x35 = 'Ero'; 0x36 = 'AF2'; 0x48 = 'valve pos'
    0x4D = 'status reg'
}

$par = [System.IO.Ports.Parity]::Even
$stop = [System.IO.Ports.StopBits]::One
if ($Framing -eq '8N1') { $par = [System.IO.Ports.Parity]::None }
if ($Framing -eq '8N2') { $par = [System.IO.Ports.Parity]::None; $stop = [System.IO.Ports.StopBits]::Two }
if ($Framing -eq '8E2') { $par = [System.IO.Ports.Parity]::Even; $stop = [System.IO.Ports.StopBits]::Two }

Write-Host ("=== AIBUS read-only sweep  port={0} {1} {2}  addr={3} ===" -f $PortName, $Baud, $Framing, $Addr)
Write-Host ("    params 0x{0:X2}..0x{1:X2}   (NO WRITES)" -f $From, $To)
Write-Host ''

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, $par, 8, $stop)
$sp.ReadTimeout = 300
$sp.WriteTimeout = 500
$sp.DtrEnable = $true
$sp.RtsEnable = $true
try { $sp.Open() } catch { Write-Host ("OPEN FAILED: " + $_.Exception.Message); exit 1 }

$rows = @()
$bad = 0
for ($code = $From; $code -le $To; $code++) {
    $frame = New-AibusRead $Addr $code
    try { $sp.DiscardInBuffer() } catch {}
    try { $sp.Write($frame, 0, $frame.Length) } catch { break }
    Start-Sleep -Milliseconds $GapMs
    $buf = New-Object 'System.Byte[]' 64
    $n = 0
    try { $n = $sp.Read($buf, 0, 64) } catch { $n = 0 }
    if ($n -le 0) { $bad++; continue }
    $arr = New-Object 'System.Byte[]' $n
    [Array]::Copy($buf, $arr, $n)
    $d = Decode-Aibus $arr $Addr
    if ($null -eq $d) { $bad++; continue }
    $nm = $names[[int]$code]
    if (-not $nm) { $nm = '' }
    $rows += [pscustomobject]@{
        Code = ('0x{0:X2}' -f $code); Name = $nm
        Value = $d.Data; Raw = $d.DataRaw
        PV = $d.PVRaw; SV = $d.SVRaw; MV = $d.MV; ST = ('0x{0:X2}' -f $d.Status)
    }
    Start-Sleep -Milliseconds 5
}

try { $sp.Close() } catch {}
$sp.Dispose()

Write-Host ''
$rows | Format-Table -AutoSize
Write-Host ("read OK: " + $rows.Count + "   failed/no-reply: " + $bad)

# save CSV
$out = 'C:\Users\endmin\Documents\Deepseek\scripts\aibus-dump.csv'
$rows | Export-Csv -Path $out -NoTypeInformation -Encoding UTF8
Write-Host ("saved: " + $out)
