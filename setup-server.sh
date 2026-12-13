#!/usr/bin/env bash
# Setup d'un serveur Debian minimal : mises à jour, outils de base, SSH, pare-feu, fail2ban, MAJ auto.
# Usage (en root) :
#   curl -fsSL https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/setup-server.sh | bash
# Options (variables d'env) :
#   INSTALL_DOCKER=1   installe Docker (+ compose)
#   HOSTNAME_NEW=nom   change le hostname
#   TIMEZONE=Europe/Paris
#   SSH_PORT=22
set -euo pipefail

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "Lance-moi en root (su - ou sudo -i)"; exit 1; }
. /etc/os-release
case "${ID:-}" in debian|ubuntu) ;; *) echo "Prévu pour Debian/Ubuntu (détecté: ${ID:-?})"; exit 1;; esac

export DEBIAN_FRONTEND=noninteractive
APT=(apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
SSH_PORT="${SSH_PORT:-22}"
TIMEZONE="${TIMEZONE:-Europe/Paris}"

log "Mise à jour du système"
"${APT[@]}" update
"${APT[@]}" full-upgrade

log "Installation des paquets de base"
"${APT[@]}" install \
  sudo curl wget git ca-certificates gnupg \
  vim nano htop tmux ncdu tree jq unzip zip rsync \
  net-tools dnsutils iputils-ping traceroute lsof \
  openssh-server ufw fail2ban unattended-upgrades apt-listchanges \
  chrony cron logrotate smartmontools bash-completion

log "Fuseau horaire : $TIMEZONE"
timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true
systemctl enable --now chrony

if [ -n "${HOSTNAME_NEW:-}" ]; then
  log "Hostname : $HOSTNAME_NEW"
  hostnamectl set-hostname "$HOSTNAME_NEW"
fi

log "SSH (port $SSH_PORT)"
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-server.conf <<CONF
Port $SSH_PORT
PermitRootLogin prohibit-password
MaxAuthTries 4
X11Forwarding no
CONF
sshd -t && systemctl enable --now ssh && systemctl reload ssh
# NB : l'auth par mot de passe reste active pour ne pas te lock dehors.
# Une fois ta clé SSH copiée, ajoute "PasswordAuthentication no" dans /etc/ssh/sshd_config.d/10-server.conf

log "Pare-feu UFW"
ufw default deny incoming
ufw default allow outgoing
ufw allow "$SSH_PORT"/tcp
ufw --force enable

log "Fail2ban"
cat > /etc/fail2ban/jail.d/sshd.local <<CONF
[sshd]
enabled = true
port = $SSH_PORT
maxretry = 5
bantime = 1h
CONF
systemctl enable fail2ban
systemctl restart fail2ban

log "Mises à jour de sécurité automatiques"
cat > /etc/apt/apt.conf.d/20auto-upgrades <<CONF
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
CONF
systemctl enable --now unattended-upgrades

if [ "${INSTALL_DOCKER:-0}" = "1" ]; then
  log "Docker"
  curl -fsSL https://get.docker.com | sh
  systemctl enable --now docker
fi

log "Nettoyage"
apt-get -y autoremove
apt-get -y clean

log "Terminé ✅"
echo "SSH sur le port $SSH_PORT, pare-feu actif, fail2ban + MAJ auto en place."
echo "IP(s) : $(hostname -I)"
[ -f /var/run/reboot-required ] && echo "⚠ Reboot recommandé : reboot"
exit 0
