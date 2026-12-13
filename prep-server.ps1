<#
  prep-server.ps1 - one command to turn a drive into a bootable, minimal Debian server installer.
  VERBOSE version: logs every step, every MB, and a progress bar every 5 seconds.
  Everything is also saved to %TEMP%\prep-server.log

  Run (PowerShell as Administrator):
    irm https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/prep-server.ps1 | iex
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
$base   = 'https://cdimage.debian.org/debian-cd/current/amd64/iso-cd'
$logFile = Join-Path $env:TEMP 'prep-server.log'
try { Start-Transcript -Path $logFile -Force | Out-Null } catch {}
$global:total = [Diagnostics.Stopwatch]::StartNew()

function Log($msg, $color = 'Gray') {
    Write-Host ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $msg) -ForegroundColor $color
}

function Show-Bar($done, $size, $label, $t, $start = 0) {
    $pct   = [int]([math]::Floor($done * 100 / $size))
    $fill  = [int]([math]::Floor($pct / 5))
    $bar   = ('#' * $fill) + ('-' * (20 - $fill))
    $secs  = [math]::Max($t.Elapsed.TotalSeconds, 0.001)
    $speed = (($done - $start) / 1MB) / $secs
    $eta   = if ($speed -gt 0) { [int](($size - $done) / 1MB / $speed) } else { 0 }
    Log ('{0} [{1}] {2}%  {3:N1}/{4:N1} MB  {5:N1} MB/s  ETA {6}s' -f $label, $bar, $pct, ($done / 1MB), ($size / 1MB), $speed, $eta) 'Cyan'
}

# Copies $in -> $out, logs every MB, shows a bar every 5 s. $pad = pad last block to 4096 (raw disk).
function Copy-Logged($in, $out, [long]$size, $label, [bool]$pad = $false, [long]$start = 0) {
    $buf = New-Object byte[] (1MB)
    $t = [Diagnostics.Stopwatch]::StartNew()
    [long]$done = $start; [long]$mb = [long][math]::Floor($start / 1MB); $lastBar = 0
    while ($true) {
        $r = 0
        while ($r -lt $buf.Length) {                       # fill the whole buffer (or hit the end)
            $n = $in.Read($buf, $r, $buf.Length - $r)
            if ($n -le 0) { break }
            $r += $n
        }
        if ($r -le 0) { break }
        $len = $r
        if ($pad -and ($r % 4096) -ne 0) {
            $len = [int]([math]::Ceiling($r / 4096) * 4096)
            [Array]::Clear($buf, $r, $len - $r)
            Log "Last block padded from $r to $len bytes"
        }
        $out.Write($buf, 0, $len)
        $done += $r
        while ($done -ge (($mb + 1) * 1MB)) {
            $mb++
            Log ('{0}: {1} MB / {2:N0} MB' -f $label, $mb, ($size / 1MB))
        }
        if (($t.Elapsed.TotalSeconds - $lastBar) -ge 5) {
            $lastBar = $t.Elapsed.TotalSeconds
            Show-Bar $done $size $label $t $start
        }
    }
    $out.Flush()
    Show-Bar $done $size $label $t $start
    Log ('{0}: finished, {1:N0} bytes in {2:N1}s' -f $label, $done, $t.Elapsed.TotalSeconds) 'Green'
}

# Download with automatic retry + resume (connections can drop on long downloads).
function Download-Resume($url, $path) {
    $head = [Net.HttpWebRequest]::Create($url); $head.Method = 'HEAD'
    $hr = $head.GetResponse(); $total = $hr.ContentLength; $hr.Close()
    Log ('Remote file size: {0:N0} bytes ({1:N1} MB)' -f $total, ($total / 1MB))
    $attempt = 0
    while ($true) {
        $have = if (Test-Path $path) { (Get-Item $path).Length } else { 0 }
        if ($have -ge $total) { break }
        $attempt++
        if ($attempt -gt 30) { throw 'Download failed too many times. Check your internet connection.' }
        try {
            Log "Download attempt $attempt - starting at byte $have"
            $req = [Net.HttpWebRequest]::Create($url)
            $req.Timeout = 30000; $req.ReadWriteTimeout = 30000
            if ($have -gt 0) { $req.AddRange([long]$have) }
            $resp = $req.GetResponse()
            $code = [int]$resp.StatusCode
            Log ("HTTP {0} {1} | {2:N0} bytes to receive | {3}" -f $code, $resp.StatusDescription, $resp.ContentLength, $resp.ContentType)
            if ($have -gt 0 -and $code -ne 206) { Log 'Server ignored resume, restarting from zero' 'Yellow'; $have = 0 }
            $mode = if ($have -gt 0) { 'Append' } else { 'Create' }
            $in  = $resp.GetResponseStream()
            $out = [IO.File]::Open($path, $mode, 'Write')
            try { Copy-Logged $in $out $total 'Download' $false $have }
            finally { $out.Close(); $in.Close(); $resp.Close() }
        }
        catch {
            Log "Connection problem: $($_.Exception.Message)" 'Yellow'
            Log 'Retrying in 3 seconds (the download will resume where it stopped)...' 'Yellow'
            Start-Sleep -Seconds 3
        }
    }
    Log 'Download complete.' 'Green'
}

try {
    # ---------- 0. Environment ----------
    Log '=== prep-server (verbose) ===' 'Yellow'
    Log "Log file: $logFile"
    Log "PowerShell $($PSVersionTable.PSVersion) | $([Environment]::OSVersion.VersionString) | user $env:USERNAME"
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Log "Running as administrator: $isAdmin"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Log 'TLS 1.2 enabled'

    # ---------- 1. Pick the drive ----------
    Log '--- Step 1/5: choose the drive ---' 'Yellow'
    $sysDisk = (Get-Partition -DriveLetter ($env:SystemDrive[0])).DiskNumber
    Log "Windows is on disk $sysDisk (it will never be offered)"
    $all = Get-Disk
    foreach ($d in $all) {
        Log ('Found disk {0}: {1} | {2:N2} GB | bus {3} | {4} | status {5}' -f $d.Number, $d.FriendlyName, ($d.Size / 1GB), $d.BusType, $d.PartitionStyle, $d.OperationalStatus)
    }
    $disks = $all | Where-Object { $_.Number -ne $sysDisk }
    if (-not $disks) { throw 'No other drive found. Plug in the drive you want to use.' }

    Write-Host "`nAvailable drives:`n"
    $disks | ForEach-Object { '{0}) {1}  -  {2:N1} GB  ({3})' -f $_.Number, $_.FriendlyName, ($_.Size / 1GB), $_.BusType }
    $n = [int](Read-Host "`nDrive number")
    $disk = $disks | Where-Object Number -eq $n
    if (-not $disk) { throw 'Invalid choice.' }
    Log "You chose disk $n ($($disk.FriendlyName))"

    Write-Host "`nEVERYTHING on '$($disk.FriendlyName)' will be erased." -ForegroundColor Red
    if ((Read-Host 'Type YES to continue') -ne 'YES') { Log 'Cancelled by user.'; return }

    # ---------- 2. Find + download the ISO ----------
    Log '--- Step 2/5: find the latest Debian netinst ISO ---' 'Yellow'
    Log "Reading $base/SHA256SUMS"
    $sums = (New-Object Net.WebClient).DownloadString("$base/SHA256SUMS")
    Log "SHA256SUMS: $($sums.Length) characters"
    $m = [regex]::Match($sums, '(?m)^(\S+)\s+(debian-[\d.]+-amd64-netinst\.iso)\s*$')
    if (-not $m.Success) { throw 'Could not find the Debian ISO in SHA256SUMS.' }
    $expected = $m.Groups[1].Value.ToUpper()
    $iso      = $m.Groups[2].Value
    $path     = Join-Path $env:TEMP $iso
    Log "ISO: $iso"
    Log "Expected SHA256: $expected"
    Log "Local path: $path"

    $need = $true
    if (Test-Path $path) {
        Log 'File already exists, checking its hash...'
        $have = (Get-FileHash $path -Algorithm SHA256).Hash.ToUpper()
        Log "Local SHA256:   $have"
        if ($have -eq $expected) { Log 'Hash matches, no need to download again.' 'Green'; $need = $false }
        else { Log 'Hash differs, downloading again.' 'Yellow'; Remove-Item $path -Force }
    }
    if ($need) {
        Download-Resume "$base/$iso" $path

        Log 'Verifying SHA256 of the download...'
        $have = (Get-FileHash $path -Algorithm SHA256).Hash.ToUpper()
        Log "Local SHA256:   $have"
        if ($have -ne $expected) { throw 'Downloaded file is corrupted (hash mismatch). Run the command again.' }
        Log 'SHA256 OK' 'Green'
    }
    $isoSize = (Get-Item $path).Length
    Log ('ISO size: {0:N0} bytes ({1:N1} MB)' -f $isoSize, ($isoSize / 1MB))
    if ($isoSize -gt $disk.Size) { throw 'The drive is too small for this ISO.' }

    # ---------- 3. Wipe the drive ----------
    Log '--- Step 3/5: wipe the drive ---' 'Yellow'
    Log 'Current partitions on the drive:'
    Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue | Format-Table -AutoSize | Out-String | Write-Host
    Log "Clear-Disk -Number $n -RemoveData -RemoveOEM"
    Clear-Disk -Number $n -RemoveData -RemoveOEM -Confirm:$false
    $after = Get-Disk -Number $n
    Log "Disk cleared. PartitionStyle now: $($after.PartitionStyle), status: $($after.OperationalStatus)" 'Green'

    # ---------- 4. Write the ISO ----------
    Log '--- Step 4/5: write the ISO to the drive (do not unplug!) ---' 'Yellow'
    if (-not ('RawDisk' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.IO; using Microsoft.Win32.SafeHandles; using System.Runtime.InteropServices;
public static class RawDisk {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern SafeFileHandle CreateFile(string f, uint a, uint s, IntPtr sa, uint d, uint fl, IntPtr t);
  public static FileStream Open(int disk, bool write) {
    uint access = write ? 0x40000000u : 0x80000000u;
    var h = CreateFile(@"\\.\PhysicalDrive" + disk, access, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new IOException("Cannot open PhysicalDrive" + disk + " (Win32 error " + Marshal.GetLastWin32Error() + ")");
    return new FileStream(h, write ? FileAccess.Write : FileAccess.Read, 4096);
  }
}
'@
        Log 'Raw disk helper compiled'
    }
    Log "Opening \\.\PhysicalDrive$n for writing"
    $raw = [RawDisk]::Open($n, $true)
    $src = [IO.File]::OpenRead($path)
    try { Copy-Logged $src $raw $isoSize 'Write' $true } finally { $src.Close(); $raw.Close() }
    Log 'Drive handle closed, data flushed.' 'Green'

    # ---------- 5. Verify ----------
    Log '--- Step 5/5: verify what was written ---' 'Yellow'
    $check = 8MB
    $a = New-Object byte[] $check
    $f = [IO.File]::OpenRead($path); $got = 0
    while ($got -lt $check) { $k = $f.Read($a, $got, $check - $got); if ($k -le 0) { break }; $got += $k }
    $f.Close()
    $b = New-Object byte[] $check
    $rd = [RawDisk]::Open($n, $false)
    $got2 = 0
    while ($got2 -lt $check) { $k = $rd.Read($b, $got2, $check - $got2); if ($k -le 0) { break }; $got2 += $k }
    $rd.Close()
    Log "Compared the first $([int]($got / 1MB)) MB (file) with $([int]($got2 / 1MB)) MB (drive)"
    $same = ($got -eq $got2)
    if ($same) { for ($i = 0; $i -lt $got; $i++) { if ($a[$i] -ne $b[$i]) { $same = $false; Log "Difference at byte $i" 'Red'; break } } }
    if (-not $same) { throw 'Verification failed: the drive does not match the ISO. Try again or use another USB stick.' }
    Log 'Verification OK: the drive matches the ISO.' 'Green'
    try { Update-HostStorageCache; Log 'Storage cache refreshed' } catch { Log "Storage cache refresh skipped: $_" }

    Log ('=== DONE in {0:N0}s ===' -f $global:total.Elapsed.TotalSeconds) 'Green'
    Write-Host @'

The drive is now a bootable Debian installer. Next:
  1. Leave the drive plugged in and reboot the machine
  2. Press the BIOS / boot menu key while it starts (F2, F12, Del or Esc)
  3. Boot from this drive (disable Secure Boot if it refuses)
  4. Choose "Install" (text mode), plug in an ethernet cable
  5. When asked for software, untick the desktop and keep only
     "SSH server" + "standard system utilities" (that's the minimal setup)
  6. Reboot and remove the drive.
'@
    Log "Full log saved in $logFile"
    try { Stop-Transcript | Out-Null } catch {}

    Write-Host 'Press E to restart straight into the BIOS, any other key to exit.' -ForegroundColor Yellow
    if ($Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown').Character -in 'e', 'E') {
        Write-Host "`nRestarting into the BIOS..."
        shutdown /r /fw /t 3
    }
}
catch {
    Log "ERROR: $($_.Exception.Message)" 'Red'
    Log "At: $($_.InvocationInfo.PositionMessage)" 'Red'
    Log "Full log saved in $logFile" 'Red'
    try { Stop-Transcript | Out-Null } catch {}
}
