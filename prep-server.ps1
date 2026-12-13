<#
  prep-server.ps1 - one command to turn a drive into a bootable, light Linux server installer.

  1. Lists your drives, you pick one
  2. Downloads Debian netinst (minimal, ~700 MB, needs internet during install)
  3. Writes it to the chosen drive (ERASES it)
  4. Tells you what to do in the BIOS

  Run (PowerShell as Administrator):
    irm https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/prep-server.ps1 | iex
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # much faster downloads in Windows PowerShell
$base = 'https://cdimage.debian.org/debian-cd/current/amd64/iso-cd'

# --- 1. Pick the drive (system disk is never listed) ---
$sysDisk = (Get-Partition -DriveLetter ($env:SystemDrive[0])).DiskNumber
$disks = Get-Disk | Where-Object { $_.Number -ne $sysDisk }
if (-not $disks) { throw 'No other drive found. Plug in the drive you want to use.' }

Write-Host "`nAvailable drives:`n"
$disks | ForEach-Object {
    '{0}) {1}  -  {2:N1} GB  ({3})' -f $_.Number, $_.FriendlyName, ($_.Size / 1GB), $_.BusType
}
$n = [int](Read-Host "`nDrive number")
$disk = $disks | Where-Object Number -eq $n
if (-not $disk) { throw 'Invalid choice.' }

Write-Host "`nEVERYTHING on '$($disk.FriendlyName)' will be erased." -ForegroundColor Red
if ((Read-Host "Type YES to continue") -ne 'YES') { return }

# --- 2. Download the latest Debian netinst ISO ---
$sums = (New-Object Net.WebClient).DownloadString("$base/SHA256SUMS")
$iso = [regex]::Match($sums, '(?m)^\S+\s+(debian-[\d.]+-amd64-netinst\.iso)\s*$').Groups[1].Value
if (-not $iso) { throw 'Could not find the Debian ISO.' }
$path = Join-Path $env:TEMP $iso
if (-not (Test-Path $path)) {
    Write-Host "Downloading $iso (~700 MB, a few minutes)..."
    Start-BitsTransfer -Source "$base/$iso" -Destination $path -DisplayName 'Debian ISO'
}

# --- 3. Write it raw to the drive ---
Write-Host 'Preparing the drive...'
Clear-Disk -Number $n -RemoveData -RemoveOEM -Confirm:$false

Add-Type -TypeDefinition @'
using System; using System.IO; using Microsoft.Win32.SafeHandles; using System.Runtime.InteropServices;
public static class RawDisk {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern SafeFileHandle CreateFile(string f, uint a, uint s, IntPtr sa, uint d, uint fl, IntPtr t);
  public static void Write(string iso, int disk) {
    var h = CreateFile(@"\\.\PhysicalDrive" + disk, 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new IOException("Cannot open drive (code " + Marshal.GetLastWin32Error() + ")");
    using (var o = new FileStream(h, FileAccess.Write, 4096))
    using (var i = File.OpenRead(iso)) {
      var buf = new byte[1024 * 1024]; int r;
      while ((r = i.Read(buf, 0, buf.Length)) > 0) {
        int len = (r + 4095) / 4096 * 4096;            // pad last block to sector size
        if (len > r) Array.Clear(buf, r, len - r);
        o.Write(buf, 0, len);
        Console.Write("\r" + (i.Position * 100 / i.Length) + "%   ");
      }
      o.Flush();
    }
  }
}
'@
Write-Host 'Writing... (a few minutes, do not unplug)'
[RawDisk]::Write($path, $n)
Write-Host ''

# --- 4. Next steps ---
Write-Host "`nDone! The drive is now a bootable Linux installer." -ForegroundColor Green
Write-Host @'

Next:
  1. Leave the drive plugged in and reboot the machine
  2. Press the BIOS / boot menu key while it starts (F2, F12, Del or Esc)
  3. Boot from this drive (disable Secure Boot if it refuses)
  4. Choose "Install" (text mode), plug in an ethernet cable
  5. When asked for software, untick the desktop and keep only
     "SSH server" + "standard system utilities" (that's the minimal setup)
  6. Reboot and remove the drive.
'@

Write-Host 'Press E to restart straight into the BIOS, any other key to exit.' -ForegroundColor Yellow
if ($Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown').Character -in 'e', 'E') {
    Write-Host "`nRestarting into the BIOS..."
    shutdown /r /fw /t 3
}
