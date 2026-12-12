# Test address pairings: the two modules may need DIFFERENT local addresses
# (self-addressed packets are often dropped).
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function NewPort([string]$name,[int]$baud,[string]$par){
    $p = switch($par){ 'Even'{[System.IO.Ports.Parity]::Even}; 'Odd'{[System.IO.Ports.Parity]::Odd}; default{[System.IO.Ports.Parity]::None} }
    $sp = New-Object System.IO.Ports.SerialPort($name,$baud,$p,8,[System.IO.Ports.StopBits]::One)
    $sp.ReadTimeout=100; $sp.WriteTimeout=1000; $sp.DtrEnable=$true; $sp.RtsEnable=$true
    return $sp
}
function DrainPort($sp,[int]$ms){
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
function Asc([byte[]]$b){ return (-join ($b | ForEach-Object { if($_ -ge 32 -and $_ -lt 127){[char]$_}else{'.'} })) }
function Hexs([byte[]]$b){ return ((($b) | ForEach-Object { $_.ToString('X2') }) -join ' ') }

# COM9 module is 8E1; set its address then return to data mode
function SetFarAddress([int]$addr){
    $sp = NewPort 'COM9' 19200 'Even'
    try { $sp.Open() } catch { Write-Host ("    COM9 open fail"); return $false }
    Start-Sleep -Milliseconds 1200
    $e=[System.Text.Encoding]::ASCII.GetBytes("+++`r`n")
    try{ $sp.DiscardInBuffer() }catch{}
    $sp.Write($e,0,$e.Length); Start-Sleep -Milliseconds 1500
    $ok = Asc (DrainPort $sp 1200)
    if (-not $ok) { Write-Host "    (no OK entering config)"; try{$sp.Close()}catch{}; $sp.Dispose(); return $false }
    $c=[System.Text.Encoding]::ASCII.GetBytes("AT+ADDR=" + $addr + "`r`n")
    $sp.Write($c,0,$c.Length); Start-Sleep -Milliseconds 800
    [void](DrainPort $sp 1200)
    $q=[System.Text.Encoding]::ASCII.GetBytes("AT+ADDR?`r`n")
    $sp.Write($q,0,$q.Length); Start-Sleep -Milliseconds 700
    $v = Asc (DrainPort $sp 1200)
    $x=[System.Text.Encoding]::ASCII.GetBytes("AT+EXIT=1`r`n")
    $sp.Write($x,0,$x.Length); Start-Sleep -Milliseconds 900
    [void](DrainPort $sp 800)
    try { $sp.Close() } catch {}
    $sp.Dispose()
    Write-Host ("    COM9 addr set -> " + $v)
    return $true
}

function TestLink([string]$label){
    $a = NewPort 'COM8' 19200 'None'
    $b = NewPort 'COM9' 19200 'Even'
    try { $a.Open() } catch { Write-Host ("    COM8 fail"); return }
    try { $b.Open() } catch { Write-Host ("    COM9 fail"); $a.Close(); return }
    $pat = [byte[]](0x01,0x03,0x00,0x00,0x00,0x01,0x84,0x0A)
    $got = 0; $detail = @()
    for ($i=0; $i -lt 2; $i++) {
        try { $b.DiscardInBuffer() } catch {}
        $a.Write($pat,0,$pat.Length)
        $r1 = DrainPort $b 2200
        if ($r1.Length) { $got++; $detail += ('A->B:' + (Hexs $r1)) }
        try { $a.DiscardInBuffer() } catch {}
        $b.Write($pat,0,$pat.Length)
        $r2 = DrainPort $a 2200
        if ($r2.Length) { $got++; $detail += ('B->A:' + (Hexs $r2)) }
        Start-Sleep -Milliseconds 250
    }
    try { $a.Close() } catch {}
    try { $b.Close() } catch {}
    $a.Dispose(); $b.Dispose()
    if ($got -gt 0) { Write-Host ("  " + $label.PadRight(18) + " *** BYTES CROSSED: " + ($detail -join ' | ')) -ForegroundColor Green }
    else { Write-Host ("  " + $label.PadRight(18) + " nothing") }
    return $got
}

Write-Host '=== address pairing test (near module stays addr=1) ==='
Write-Host ''
foreach ($farAddr in @(0,2,3,1)) {
    if (-not (SetFarAddress $farAddr)) { continue }
    Start-Sleep -Seconds 1
    [void](TestLink ("near=1 far=" + $farAddr))
    Start-Sleep -Seconds 1
}

Write-Host ''
Write-Host 'done'
