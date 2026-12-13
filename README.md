# server-windows-prep

One command (PowerShell, as Administrator) that turns a drive of your choice into a bootable installer for [Alpine Linux](https://alpinelinux.org), a very light distro for servers.

```powershell
powershell -ExecutionPolicy Bypass -File .\prep-server.ps1
```

It lists your drives (never the Windows one), downloads the latest Alpine ISO, writes it to the drive (**erases it**), then tells you what to do in the BIOS.
