#!/usr/bin/env bash
# Setup d'un serveur Debian : affiche le plan, demande confirmation, installe tout,
# génère une clé SSH, la sauvegarde en 4 copies protégées, propose une copie sur clé USB.
# Usage (en root) :
#   curl -fsSL https://raw.githubusercontent.com/rolbubx/server-windows-prep/main/setup-server.sh | bash
# Options (variables d'env) :
#   INSTALL_DOCKER=1   installe Docker (+ compose)
#   HOSTNAME_NEW=nom   change le hostname
#   TIMEZONE=Europe/Paris
#   SSH_PORT=22
#   ASSUME_YES=1       pas de questions (USB ignorée)
set -euo pipefail

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m%s\033[0m\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "Lance-moi en root (su - ou sudo -i)"; exit 1; }
. /etc/os-release
case "${ID:-}" in debian|ubuntu) ;; *) echo "Prévu pour Debian/Ubuntu (détecté: ${ID:-?})"; exit 1;; esac

export DEBIAN_FRONTEND=noninteractive
APT=(apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
SSH_PORT="${SSH_PORT:-22}"
TIMEZONE="${TIMEZONE:-Europe/Paris}"
ASSUME_YES="${ASSUME_YES:-0}"
INSTALL_DOCKER="${INSTALL_DOCKER:-0}"

# Questions : on lit sur le terminal (le script arrive par un pipe depuis curl)
TTY=""
if [ "$ASSUME_YES" != "1" ] && [ -r /dev/tty ] && : </dev/tty 2>/dev/null; then TTY=/dev/tty; fi
ask() { # ask "question" default(y|n) -> 0 si oui
  local q="$1" def="${2:-n}" a hint="[o/N]"
  [ "$def" = y ] && hint="[O/n]"
  [ -n "$TTY" ] || { [ "$def" = y ]; return; }
  read -r -p "$q $hint " a <"$TTY" || a=""
  case "${a:-}" in o|O|y|Y|oui) return 0;; n|N|non) return 1;; *) [ "$def" = y ];; esac
}

PACKAGES=(
  sudo curl wget git ca-certificates gnupg
  vim nano htop tmux ncdu tree jq unzip zip rsync
  net-tools dnsutils iputils-ping traceroute lsof
  openssh-server ufw fail2ban unattended-upgrades apt-listchanges
  chrony cron logrotate smartmontools bash-completion
)
KEY_NAME="server_ed25519"
KEY_DIRS=(/root/.ssh /root/.key-backup /var/backups/ssh-keys /etc/ssh/keys-backup)

# ---------- 1. LE PLAN ----------
cat <<PLAN

════════════════ CE QUE JE VAIS FAIRE ════════════════
 1. Mise à jour complète du système (apt full-upgrade)
 2. Installation de ${#PACKAGES[@]} paquets :
    ${PACKAGES[*]}
 3. Fuseau horaire : $TIMEZONE  +  synchro de l'heure (chrony)
$( [ -n "${HOSTNAME_NEW:-}" ] && echo " 3b. Hostname : $HOSTNAME_NEW" )
 4. SSH : port $SSH_PORT, login root par clé uniquement, 4 essais max
 5. Pare-feu UFW : tout bloqué en entrée sauf SSH ($SSH_PORT/tcp)
 6. fail2ban : ban 1h après 5 échecs SSH
 7. Mises à jour de sécurité automatiques
$( [ "$INSTALL_DOCKER" = 1 ] && echo " 8. Docker + compose" )
 9. Génération d'une clé SSH ed25519 (sans passphrase), ajoutée à
    /root/.ssh/authorized_keys
10. Sauvegarde de la clé (privée + publique) en 4 copies protégées (chmod 600/700) :
$(for d in "${KEY_DIRS[@]}"; do echo "      - $d/"; done)
11. Affichage des clés, puis proposition de copie sur clé USB
══════════════════════════════════════════════════════
PLAN
ask "On y va ?" y || { echo "Annulé."; exit 0; }

# ---------- 2. SETUP ----------
log "Mise à jour du système"
"${APT[@]}" update
"${APT[@]}" full-upgrade

log "Installation des paquets"
"${APT[@]}" install "${PACKAGES[@]}"

log "Fuseau horaire : $TIMEZONE"
timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true
systemctl enable --now chrony

if [ -n "${HOSTNAME_NEW:-}" ]; then
  log "Hostname : $HOSTNAME_NEW"
  hostnamectl set-hostname "$HOSTNAME_NEW"
fi

log "Clé SSH"
install -d -m 700 /root/.ssh
if [ ! -f "/root/.ssh/$KEY_NAME" ]; then
  ssh-keygen -q -t ed25519 -N "" -C "root@$(hostname)-$(date +%F)" -f "/root/.ssh/$KEY_NAME"
else
  warn "Clé déjà existante, réutilisée."
fi
touch /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys
grep -qF "$(cut -d' ' -f1,2 /root/.ssh/$KEY_NAME.pub)" /root/.ssh/authorized_keys \
  || cat "/root/.ssh/$KEY_NAME.pub" >> /root/.ssh/authorized_keys

log "SSH (port $SSH_PORT)"
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-server.conf <<CONF
Port $SSH_PORT
PermitRootLogin prohibit-password
MaxAuthTries 4
X11Forwarding no
CONF
sshd -t && systemctl enable --now ssh && systemctl reload ssh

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

if [ "$INSTALL_DOCKER" = "1" ]; then
  log "Docker"
  curl -fsSL https://get.docker.com | sh
  systemctl enable --now docker
fi

log "Nettoyage"
apt-get -y autoremove
apt-get -y clean

# ---------- 3. SAUVEGARDE DES CLÉS (4 copies) ----------
log "Sauvegarde de la clé SSH en 4 copies"
for d in "${KEY_DIRS[@]}"; do
  install -d -m 700 "$d"
  if [ "$d" != /root/.ssh ]; then
    install -m 600 "/root/.ssh/$KEY_NAME"     "$d/$KEY_NAME"
    install -m 644 "/root/.ssh/$KEY_NAME.pub" "$d/$KEY_NAME.pub"
  fi
  chmod 600 "$d/$KEY_NAME"
  echo "  ✔ $d/$KEY_NAME"
done
warn "Note : les 4 copies sont sur le même disque. Si le disque meurt, elles meurent avec — garde aussi une copie hors serveur."

# ---------- 4. LES CLÉS ----------
IP="$(hostname -I | awk '{print $1}')"
echo
echo "════════════════ TES CLÉS SSH ════════════════"
echo "── PUBLIQUE ($KEY_NAME.pub) ──"
cat "/root/.ssh/$KEY_NAME.pub"
echo
echo "── PRIVÉE ($KEY_NAME) — à garder secrète ──"
cat "/root/.ssh/$KEY_NAME"
echo "══════════════════════════════════════════════"
echo "Connexion depuis ton PC (après avoir enregistré la privée dans un fichier) :"
echo "  ssh -i $KEY_NAME -p $SSH_PORT root@$IP"

# ---------- 5. COPIE USB ----------
if ask "Copier la clé publique ET privée sur une clé USB ?" n; then
  mapfile -t USBS < <(lsblk -rpno NAME,TYPE,TRAN,RM,SIZE,LABEL,FSTYPE 2>/dev/null \
    | awk '$2=="part" && $7!="" && ($4=="1" || $3=="usb"){print}')
  if [ ${#USBS[@]} -eq 0 ]; then
    warn "Aucune partition USB détectée (branche la clé puis relance : cp les fichiers de /root/.ssh/$KEY_NAME*)."
  else
    echo "Partitions USB trouvées :"
    for i in "${!USBS[@]}"; do echo "  [$i] ${USBS[$i]}"; done
    read -r -p "Numéro à utiliser : " n <"$TTY" || n=""
    if [[ "$n" =~ ^[0-9]+$ ]] && [ -n "${USBS[$n]:-}" ]; then
      DEV="$(awk '{print $1}' <<<"${USBS[$n]}")"
      MNT="$(mktemp -d)"
      if mount "$DEV" "$MNT"; then
        DEST="$MNT/ssh-keys-$(hostname)"
        mkdir -p "$DEST"
        cp "/root/.ssh/$KEY_NAME" "/root/.ssh/$KEY_NAME.pub" "$DEST/"
        chmod 600 "$DEST/$KEY_NAME" 2>/dev/null || true   # ignoré sur FAT/exFAT
        sync
        umount "$MNT" && rmdir "$MNT"
        echo "✔ Copiée sur $DEV (dossier ssh-keys-$(hostname)). Tu peux la retirer."
      else
        warn "Impossible de monter $DEV."; rmdir "$MNT"
      fi
    else
      warn "Choix invalide, USB ignorée."
    fi
  fi
fi

log "Terminé ✅"
echo "SSH port $SSH_PORT · pare-feu actif · fail2ban + MAJ auto · IP : $(hostname -I)"
warn "L'auth par mot de passe SSH reste active. Une fois la clé testée depuis ton PC, ajoute 'PasswordAuthentication no' dans /etc/ssh/sshd_config.d/10-server.conf puis 'systemctl reload ssh'."
[ -f /var/run/reboot-required ] && warn "Reboot recommandé : reboot"
exit 0
