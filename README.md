# server-windows-prep

One command (in PowerShell opened **as Administrator**) that turns a drive of your choice into a bootable installer for minimal [Debian](https://www.debian.org) (netinst, no desktop).

```powershell
irm https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/prep-server.ps1 | iex
```

It lists your drives (never the Windows one), downloads the latest Debian netinst ISO, writes it to the drive (**erases it**), then tells you what to do in the BIOS.

## Setup du serveur (Debian)

Une fois Debian installé, une commande **en root** sur le serveur : met à jour, installe les outils de base (git, curl, htop, tmux…), SSH, pare-feu UFW, fail2ban et les mises à jour de sécurité automatiques.

```bash
curl -fsSL https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/setup-server.sh | bash
```

Options (variables d'env), ex. avec Docker et un hostname :

```bash
curl -fsSL https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/setup-server.sh | INSTALL_DOCKER=1 HOSTNAME_NEW=monserveur bash
```

Dispo : `INSTALL_DOCKER`, `HOSTNAME_NEW`, `TIMEZONE` (défaut `Europe/Paris`), `SSH_PORT` (défaut `22`).
