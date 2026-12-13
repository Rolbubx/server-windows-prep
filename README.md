# server-windows-prep

One command (in PowerShell opened **as Administrator**) that turns a drive of your choice into a bootable installer for minimal [Debian](https://www.debian.org) (netinst, no desktop).

```powershell
irm https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/prep-server.ps1 | iex
```

It lists your drives (never the Windows one), downloads the latest Debian netinst ISO, writes it to the drive (**erases it**), then tells you what to do in the BIOS.
