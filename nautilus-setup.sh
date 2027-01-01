#!/usr/bin/env bash
# Host setup for Nautilus, on a fresh Bazzite (KDE, Nvidia) install. See REBUILD.md.
# Run from your own account, in the desktop session:
#   sudo ./nautilus-setup.sh all                  everything that doesn't need the old PC
#   sudo ./nautilus-setup.sh migrate user@old-ip  move the stack from the old PC and start it
#   sudo ./nautilus-setup.sh copy user@old-ip     copy ahead of time, leaving the old PC running
#   sudo ./nautilus-setup.sh trial                after 'copy': test without the VPN and qBittorrent
# Every step can also be run on its own, and is safe to run again.
set -euo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
MEDIA=/var/mnt/media
MEDIA_BYTES=800000000000
SUNSHINE=dev.lizardbyte.app.Sunshine
LAN=192.168.50.0/24
UNITS=/etc/containers/systemd
SERVICES=(gluetun qbittorrent flaresolverr prowlarr radarr sonarr jellyfin)

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
USER_NAME=${SUDO_USER:?Run with sudo from your own account}
USER_HOME=$(getent passwd "$USER_NAME" | cut -d: -f6)

die() { echo "ERROR: $*" >&2; exit 1; }

# Run a command as you, with access to your desktop session.
as_user() {
  local run
  run=/run/user/$(id -u "$USER_NAME")
  sudo -u "$USER_NAME" env "XDG_RUNTIME_DIR=$run" "DBUS_SESSION_BUS_ADDRESS=unix:path=$run/bus" "$@"
}

lan_ip() { ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p'; }

base() {
  systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
  systemctl enable --now sshd

  install -d /etc/plasmalogin.conf.d
  printf '[Autologin]\nUser=%s\nSession=plasma.desktop\n' "$USER_NAME" \
    > /etc/plasmalogin.conf.d/autologin.conf

  # No idle lock, so a controller or remote lands on the desktop, not a password prompt.
  sudo -u "$USER_NAME" kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false

  # Bazzite's announcement pop-ups.
  sudo -u "$USER_NAME" install -d "$USER_HOME/.config/autostart"
  printf '[Desktop Entry]\nType=Application\nName=Bazzite Announcements\nHidden=true\n' |
    sudo -u "$USER_NAME" tee "$USER_HOME/.config/autostart/bazzite-announcement.desktop" >/dev/null

  # Start Steam with the desktop, so Remote Play works after a power-on.
  local autostart=$USER_HOME/.config/autostart
  if [[ ! -e $autostart/steam.desktop ]]; then
    install -d -o "$USER_NAME" -g "$USER_NAME" "$USER_HOME/.config" "$autostart"
    install -o "$USER_NAME" -g "$USER_NAME" -m 644 /usr/share/applications/steam.desktop "$autostart/"
    sed -i 's|^Exec=/usr/bin/bazzite-steam %U|Exec=/usr/bin/bazzite-steam -silent %U|' "$autostart/steam.desktop"
  fi
  # Without -pipewire, Remote Play can't capture the desktop on Wayland.
  sed -i 's|^Exec=/usr/bin/bazzite-steam -silent %U|Exec=/usr/bin/bazzite-steam -silent -pipewire %U|' "$autostart/steam.desktop"

  # The default zone already opens 1025-65535 (RDP, Sunshine, Remote Play).
  firewall-cmd --permanent --add-service=ssh --add-service=samba
  firewall-cmd --reload

  hostnamectl set-hostname nautilus
  # Keeps published container ports working after a firewall reload.
  systemctl enable netavark-firewalld-reload.service
}

partition() {
  if mountpoint -q "$MEDIA"; then
    echo "$MEDIA is already mounted; skipping."
    return
  fi
  local part disk root_part media_part media last
  part=$(findmnt -no SOURCE /var)
  part=${part%%\[*}
  disk=/dev/$(lsblk -no PKNAME "$part")
  [[ -b $disk && -b $part ]] || die "couldn't find the disk holding /var"
  root_part=$(<"/sys/class/block/${part##*/}/partition")
  media_part=$((root_part + 1))
  # nvme0n1 -> nvme0n1p4, sda -> sda4
  media=${part%"$root_part"}$media_part
  [[ ! -e $media ]] || die "$media already exists; nothing done"
  last=$(sfdisk -d "$disk" | grep -c '^/dev/')
  [[ $root_part -eq $last ]] || die "$part isn't the last partition on $disk; make the media partition by hand"

  local sector start size end media_start new_size
  sector=$(blockdev --getss "$disk")
  start=$(<"/sys/class/block/${part##*/}/start")
  size=$(<"/sys/class/block/${part##*/}/size")
  # sysfs counts in 512-byte units whatever the sector size is
  [[ $sector -eq 512 ]] || die "expected 512-byte sectors"
  end=$((start + size))
  media_start=$(( (end - MEDIA_BYTES / sector) / 2048 * 2048 ))
  new_size=$((media_start - start))
  (( new_size * sector > 500000000000 )) || die "OS partition would end up under 500 GB"

  echo "$part: $((size * sector / 1000000000)) GB -> $((new_size * sector / 1000000000)) GB"
  echo "$media: new, $(( (end - media_start) * sector / 1000000000 )) GB, mounted at $MEDIA"
  echo "This rewrites the partition table of the running system. A power cut or bug"
  echo "here can lose everything on $disk."
  read -rp "Type 'shrink' to continue: " answer
  [[ $answer == shrink ]] || die "aborted"

  sfdisk -d "$disk" > "$USER_HOME/partition-table.backup"
  chown "$USER_NAME:" "$USER_HOME/partition-table.backup"

  # Filesystem first, 1 GiB smaller than the new partition, then the partition.
  btrfs filesystem resize "$((new_size * sector - 1073741824))" /var
  echo ",${new_size}" | sfdisk --no-reread -N "$root_part" "$disk"
  partx -u --nr "$root_part" "$disk"
  btrfs filesystem resize max /var

  echo "start=${media_start}, size=$((end - media_start)), type=linux" \
    | sfdisk --no-reread --append "$disk"
  partx -a --nr "$media_part" "$disk" || true
  udevadm settle
  mkfs.btrfs -L media "$media"

  echo "UUID=$(blkid -s UUID -o value "$media") $MEDIA btrfs compress=zstd:1,noatime,nofail 0 0" >> /etc/fstab
  mkdir -p "$MEDIA"
  systemctl daemon-reload
  mount "$MEDIA"
  install -d -o "$USER_NAME" -g "$USER_NAME" "$MEDIA" "$MEDIA/media" "$MEDIA/torrents"
  echo "Media partition mounted at $MEDIA."
}

gpu() {
  # Lets containers open the GPU and /dev/net/tun under SELinux.
  setsebool -P container_use_devices on
  podman run --rm --device nvidia.com/gpu=all docker.io/library/ubuntu nvidia-smi -L
}

samba() {
  mountpoint -q "$MEDIA" || die "$MEDIA is not mounted; run 'partition' first"
  id mediashare &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin mediashare
  [[ -e /etc/samba/smb.conf.orig ]] || cp /etc/samba/smb.conf /etc/samba/smb.conf.orig
  # Replaces the stock config, which also shares home directories and printers.
  cat > /etc/samba/smb.conf <<CONF
[global]
	workgroup = WORKGROUP
	security = user
	passdb backend = tdbsam
	load printers = no

[media]
	path = $MEDIA/media
	valid users = mediashare
	read only = yes
CONF
  testparm -s >/dev/null
  setsebool -P samba_export_all_ro on
  if ! pdbedit -u mediashare &>/dev/null; then
    echo "Set the password for the 'mediashare' share user:"
    smbpasswd -a mediashare
  fi
  systemctl enable smb
  systemctl restart smb
}

# Value of KEY from a compose-style .env file, or the default.
env_get() {
  local v
  v=$(sed -n "s/^$2=//p" "$1" | tail -1 | tr -d '\r')
  case $v in
    \"*\") v=${v:1:-1} ;;
    \'*\') v=${v:1:-1} ;;
    *) v=${v%%[[:space:]]#*}
       v=${v%"${v##*[![:space:]]}"} ;;
  esac
  printf '%s' "${v:-${3-}}"
}

# Fill the @PLACEHOLDERS@ in quadlet/ from .env and install the units.
install_units() {
  local env=$REPO/.env config media key f k
  [[ -f $env ]] || die "no .env; run 'migrate', or copy .env.example and fill it in"
  config=$(env_get "$env" CONFIG_ROOT "$USER_HOME/config")
  media=$(env_get "$env" MEDIA_ROOT "$MEDIA")
  key=$(env_get "$env" WIREGUARD_PRIVATE_KEY)
  [[ -n $key ]] || die "WIREGUARD_PRIVATE_KEY is empty in .env"
  [[ $config == /* && $media == /* ]] || die "CONFIG_ROOT and MEDIA_ROOT must be absolute paths"

  declare -A vars=(
    [CONFIG_ROOT]=$config
    [MEDIA_ROOT]=$media
    [TZ]=$(env_get "$env" TZ America/New_York)
    [PUID]=$(env_get "$env" PUID 1000)
    [PGID]=$(env_get "$env" PGID 1000)
    [VPN_SERVER_COUNTRIES]=$(env_get "$env" VPN_SERVER_COUNTRIES Netherlands)
    [LAN_SUBNET]=$(env_get "$env" LAN_SUBNET "$LAN")
    [JELLYFIN_URL]=$(env_get "$env" JELLYFIN_URL http://nautilus:8096)
    [CONTAINER_DNS]=$(env_get "$env" CONTAINER_DNS 1.1.1.1)
  )
  local args=()
  for k in "${!vars[@]}"; do args+=(-e "s|@$k@|${vars[$k]}|g"); done

  local puid=${vars[PUID]} pgid=${vars[PGID]}
  for f in "${SERVICES[@]}"; do install -d -o "$puid" -g "$pgid" "$config/$f"; done
  install -d -o "$puid" -g "$pgid" "$config" "$media/media" "$media/torrents"
  install -m 755 "$REPO/config/gluetun/port-sync.sh" "$config/gluetun/port-sync.sh"

  install -d -m 700 /etc/arr-stack
  (umask 077; printf 'WIREGUARD_PRIVATE_KEY=%s\n' "$key" > /etc/arr-stack/gluetun.env)

  install -d "$UNITS"
  for f in "$REPO"/quadlet/*.{container,network}; do
    sed "${args[@]}" "$f" > "$UNITS/${f##*/}"
  done
  install -m 644 "$REPO/quadlet/arr-stack.target" /etc/systemd/system/arr-stack.target
  systemctl daemon-reload
}

service() {
  mountpoint -q "$MEDIA" || die "$MEDIA is not mounted"
  read -rp "Is every other copy of this stack stopped? They share one WireGuard key. [y/N] " answer
  [[ $answer == [yY] ]] || die "stop it first"

  install_units
  systemctl enable arr-stack.target
  systemctl restart arr-stack.target
  # 'restart' on a target returns early; this waits for each service.
  local s
  for s in "${SERVICES[@]}"; do systemctl start "$s.service"; done

  local vpn_ip home_ip
  vpn_ip=$(podman exec qbittorrent curl -fsS --max-time 20 https://api.ipify.org) || vpn_ip=
  home_ip=$(curl -fsS --max-time 20 https://api.ipify.org) || home_ip=
  if [[ -n $vpn_ip && -n $home_ip && $vpn_ip != "$home_ip" ]]; then
    echo "qBittorrent is going out through the VPN ($vpn_ip)."
  elif [[ -n $vpn_ip && $vpn_ip == "$home_ip" ]]; then
    systemctl stop qbittorrent.service gluetun.service
    die "qBittorrent was using your home IP; stopped it"
  else
    echo "WARNING: couldn't compare IPs. Check qBittorrent's public IP before using it."
  fi
}

# 'copy' only reads from the old PC. 'migrate' also stops its stack and starts it here.
# The repo is expected at the same path on both; set OLD_REPO if it isn't.
migrate() {
  local mode=$1 old=${2:-}
  [[ -n $old ]] || die "usage: sudo $0 $mode user@old-ip"
  # Once the stack has run here, copying again would destroy newer data.
  if systemctl is-enabled --quiet arr-stack.target 2>/dev/null; then
    die "the stack is already set up here; copying would overwrite it"
  fi
  mountpoint -q "$MEDIA" || die "$MEDIA is not mounted; run 'all' first"
  # One shared connection, so you're asked for the password at most once.
  local ssh=(sudo -u "$USER_NAME" ssh -o ControlMaster=auto
             -o "ControlPath=$USER_HOME/.ssh/cm-%C" -o ControlPersist=600)

  local dir=${OLD_REPO:-$REPO} remote_env old_config old_media config need free
  remote_env=$(mktemp)
  # shellcheck disable=SC2064
  trap "rm -f '$remote_env'" EXIT
  "${ssh[@]}" "$old" "cat '$dir/.env'" > "$remote_env" || die "no .env in $dir on $old; set OLD_REPO"
  old_config=$(env_get "$remote_env" CONFIG_ROOT)
  old_media=$(env_get "$remote_env" MEDIA_ROOT)
  [[ $old_config == /* && $old_media == /* ]] || die "the old .env needs absolute CONFIG_ROOT and MEDIA_ROOT"
  config=$USER_HOME/config

  # du counts hardlinked files once.
  need=$("${ssh[@]}" "$old" "du -sxB1 '$old_media' | cut -f1")
  free=$(df --output=avail -B1 "$MEDIA" | tail -1)
  # Data already copied counts toward the space, so reruns still pass.
  free=$((free + $(du -sxB1 "$MEDIA" | cut -f1)))
  echo "Media on the old PC: $((need / 1000000000)) GB. Room here: $((free / 1000000000)) GB."
  (( need < free )) || die "it won't fit; prune on the old PC first"

  if [[ $mode == migrate ]]; then
    echo "This stops the media stack on $old and copies it here."
    read -rp "Continue? [y/N] " answer
    [[ $answer == [yY] ]] || die "aborted"
    "${ssh[@]}" -t "$old" "sudo systemctl disable --now arr-stack.target &&
      sudo systemctl stop ${SERVICES[*]/%/.service}"
  fi

  # Stop any trial containers, so live databases aren't copied over.
  systemctl stop "${SERVICES[@]/%/.service}" 2>/dev/null || true
  # --delete keeps this an exact mirror, so nothing stale survives a later run.
  local rsync=(rsync -aH --delete --info=progress2 -e "${ssh[*]}")
  install -d -o "$USER_NAME" -g "$USER_NAME" "$config"
  # --checksum: databases copied while live must not be mistaken for up to date.
  "${rsync[@]}" --checksum "$old:$old_config/" "$config/"
  "${rsync[@]}" "$old:$old_media/" "$MEDIA/"

  # Streaming logins and paired devices, so nothing needs pairing again. The screen
  # token belongs to the old display, so it stays behind.
  local state=.var/app/$SUNSHINE/config/sunshine
  # A running Sunshine could write its own state back over the copy.
  as_user systemctl --user stop "app-$SUNSHINE.service" 2>/dev/null || true
  as_user mkdir -p "$USER_HOME/$state" "$USER_HOME/.ssh"
  "${rsync[@]}" --exclude=portal_token --exclude='sunshine.log*' "$old:$state/" "$USER_HOME/$state/"
  "${ssh[@]}" "$old" 'cat .ssh/authorized_keys 2>/dev/null || true' |
    as_user sh -c 'cat >> .ssh/authorized_keys.new; touch .ssh/authorized_keys
      sort -u .ssh/authorized_keys .ssh/authorized_keys.new -o .ssh/authorized_keys
      rm .ssh/authorized_keys.new; chmod 600 .ssh/authorized_keys' 

  # The old .env, with this machine's values.
  local ip
  ip=$(lan_ip)
  read -rp "This PC's reserved IP [$ip]: " answer
  ip=${answer:-$ip}
  (umask 077
   { grep -vE '^(MEDIA_ROOT|CONFIG_ROOT|LAN_SUBNET|JELLYFIN_URL)=' "$remote_env" || true
     printf '\nMEDIA_ROOT=%s\nCONFIG_ROOT=%s\nLAN_SUBNET=%s\nJELLYFIN_URL=http://%s:8096\n' \
       "$MEDIA" "$config" "$LAN" "$ip"
   } > "$REPO/.env")
  chown "$USER_NAME:" "$REPO/.env"

  # Reapply this machine's settings over the copied Sunshine config.
  sunshine_setup

  if [[ $mode == copy ]]; then
    echo "Copied. The old PC is untouched and nothing was started here."
    echo "To test this machine: sudo $0 trial. To switch over: sudo $0 migrate $old"
    return
  fi

  service
}

# Everything except the VPN and qBittorrent, so the old PC can keep running.
# Not enabled at boot, and 'copy' or 'migrate' replaces whatever changes here.
trial() {
  if systemctl is-enabled --quiet arr-stack.target 2>/dev/null; then
    die "the full stack is already set up here"
  fi
  mountpoint -q "$MEDIA" || die "$MEDIA is not mounted"
  install_units
  local s
  for s in flaresolverr prowlarr radarr sonarr jellyfin; do systemctl start "$s.service"; done
  echo "Started. Jellyfin is on :8096, Prowlarr :9696, Radarr :7878, Sonarr :8989."
  echo "Downloads stay on the old PC. Radarr and Sonarr will report qBittorrent as unreachable."
}

tailscale_setup() {
  systemctl enable --now tailscaled
  # Prints a login URL the first time. No firewall change is needed.
  tailscale status >/dev/null 2>&1 || tailscale up
}

remote_desktop() {
  local data=$USER_HOME/.local/share/krdpserver
  if [[ ! -f $data/krdp.crt ]]; then
    as_user mkdir -p "$data"
    as_user openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=nautilus \
      -keyout "$data/krdp.key" -out "$data/krdp.crt" 2>/dev/null
  fi
  # Sign in with your normal PC account.
  local key value
  for key in Autostart=true SystemUserEnabled=true "Certificate=$data/krdp.crt" "CertificateKey=$data/krdp.key"; do
    value=${key#*=}
    as_user kwriteconfig6 --file krdpserverrc --group General --key "${key%%=*}" "$value"
  done
  # Approve screen sharing ahead of time: nobody is there to click the prompt.
  as_user flatpak permission-set kde-authorized remote-desktop org.kde.krdpserver yes
  as_user systemctl --user enable app-org.kde.krdpserver.service
  as_user systemctl --user restart app-org.kde.krdpserver.service

  # Keep the taskbar from covering games.
  as_user qdbus-qt6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript \
    'panels().forEach(function(p){ p.hiding="autohide" })'
}

# Does what 'ujust setup-sunshine' does, whose installer fails to write the controller rules.
sunshine_setup() {
  local dir=$USER_HOME/.var/app/$SUNSHINE/config/sunshine unit=app-$SUNSHINE.service files tmp
  flatpak info "$SUNSHINE" &>/dev/null || flatpak install --system -y flathub "$SUNSHINE"
  files=$(flatpak info --show-location "$SUNSHINE")/files/share/sunshine

  as_user mkdir -p "$USER_HOME/.config/systemd/user" "$dir"
  as_user cp "$files/systemd/user/$unit" "$USER_HOME/.config/systemd/user/"
  install -m 644 "$files/modules-load.d/60-sunshine.conf" /etc/modules-load.d/
  modprobe uhid
  install -m 644 "$files/udev/rules.d/60-sunshine.rules" /etc/udev/rules.d/
  udevadm control --reload-rules
  udevadm trigger

  # capture: auto-detection hangs. system_tray: stops the pop-ups.
  # csrf: lets another device submit the pairing PIN by IP address.
  # *_as_ds4: a gyro or touchpad (Steam Controller, Deck) doesn't mean a DualSense.
  # global_prep_cmd: switches the display to suit the Moonlight client, and back afterwards.
  as_user install -m 755 "$REPO/config/sunshine/display-mode.py" "$dir/"
  as_user touch "$dir/sunshine.conf"
  sed -i -e '/^global_prep_cmd *=/d' -e '/^capture *=/d' -e '/^system_tray *=/d' -e '/^csrf_allowed_origins *=/d' -e '/^motion_as_ds4 *=/d' -e '/^touchpad_as_ds4 *=/d' "$dir/sunshine.conf"
  printf 'capture = portal\nsystem_tray = disabled\ncsrf_allowed_origins = https://%s:47990\n' "$(lan_ip)" \
    >> "$dir/sunshine.conf"
  printf 'motion_as_ds4 = disabled\ntouchpad_as_ds4 = disabled\n' >> "$dir/sunshine.conf"
  local switch="flatpak-spawn --host $dir/display-mode.py"
  # shellcheck disable=SC2016  # Sunshine's shell expands these, not this one.
  printf 'global_prep_cmd = [{"do":"sh -c \\"%s on $SUNSHINE_CLIENT_WIDTH $SUNSHINE_CLIENT_HEIGHT $SUNSHINE_CLIENT_FPS\\"","undo":"%s off"}]\n' \
    "$switch" "$switch" >> "$dir/sunshine.conf"

  [[ -f $dir/apps.json ]] ||
    echo '{"env":{},"apps":[{"name":"Desktop","image-path":"desktop.png"}]}' | as_user tee "$dir/apps.json" >/dev/null
  tmp=$(mktemp)
  jq 'if any(.apps[]; .name == "Steam Big Picture") then . else .apps += [{
        "name": "Steam Big Picture",
        "detached": ["setsid flatpak-spawn --host /usr/bin/bazzite-steam steam://open/bigpicture"],
        "prep-cmd": [{"do": "", "undo": "setsid flatpak-spawn --host /usr/bin/bazzite-steam steam://close/bigpicture"}],
        "image-path": "steam.png"}] end' "$dir/apps.json" > "$tmp"
  cat "$tmp" > "$dir/apps.json"
  rm -f "$tmp"

  if [[ ! -f $dir/sunshine_state.json ]]; then
    local name password
    read -rp "Choose a username for Sunshine's web page: " name
    read -rsp "Password: " password; echo
    as_user flatpak run --command=sunshine "$SUNSHINE" --creds "$name" "$password"
  fi

  as_user flatpak permission-set kde-authorized remote-desktop "$SUNSHINE" yes
  # No pop-up on each connection. Screencast failures still notify.
  as_user kwriteconfig6 --file xdg-desktop-portal-kde.notifyrc \
    --group Event/remotedesktopstarted --key Action ''
  as_user systemctl --user daemon-reload
  as_user systemctl --user enable "$unit"
  as_user systemctl --user restart "$unit"
}

# A monitor that exists only in software, on an empty port, with the modes Moonlight clients ask for.
# See config/sunshine/make-edid.py. Takes effect after a reboot.
VD_EDID=/etc/firmware/edid/nautilus-vd.bin

virtual_display() {
  local port=${1:-} status path
  if [[ $(rpm-ostree kargs) == *drm.edid_firmware=*"${VD_EDID##*/}"* ]]; then
    echo "The virtual display is already set up; to move it, run virtual-display-remove first."
    return
  fi
  # Unnamed: DP-2 if it is empty, else another empty DisplayPort.
  if [[ -z $port ]]; then
    for path in /sys/class/drm/card*-DP-2 /sys/class/drm/card*-DP-*; do
      [[ -f $path/status && $(<"$path/status") == disconnected ]] || continue
      port=${path##*/}
      port=${port#*-}
      break
    done
    [[ -n $port ]] || die "no empty DisplayPort for the virtual display"
  fi
  status=$(cat /sys/class/drm/card*-"$port"/status) || die "no port named $port"
  [[ $status == disconnected ]] || die "$port is $status; pick an empty port, or run virtual-display-remove first"
  install -d /etc/firmware/edid
  "$REPO/config/sunshine/make-edid.py" "$VD_EDID"
  rpm-ostree initramfs-etc --track="$VD_EDID"
  rpm-ostree kargs --append-if-missing=firmware_class.path=/etc/firmware \
    --append-if-missing="drm.edid_firmware=$port:edid/${VD_EDID##*/}" \
    --append-if-missing="video=$port:e"
  echo "Virtual display set up on $port. Reboot to use it."
  echo "If the picture is lost, pick the second entry in the boot menu, then run virtual-display-remove."
}

virtual_display_remove() {
  local arg port args=()
  for arg in $(rpm-ostree kargs); do
    if [[ $arg == drm.edid_firmware=*"${VD_EDID##*/}" ]]; then
      port=${arg#*=}
      args+=("--delete-if-present=$arg" "--delete-if-present=video=${port%%:*}:e"
        --delete-if-present=firmware_class.path=/etc/firmware)
    fi
  done
  ((${#args[@]})) && rpm-ostree kargs "${args[@]}"
  rpm-ostree initramfs-etc --untrack="$VD_EDID" || true
  rm -f "$VD_EDID"
  echo "Virtual display removed. Reboot to finish."
}

ssh_keys_only() {
  [[ -s $USER_HOME/.ssh/authorized_keys ]] || die "add a key to $USER_HOME/.ssh/authorized_keys first"
  # 00- so it wins: sshd keeps the first value it reads.
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
    > /etc/ssh/sshd_config.d/00-keys-only.conf
  sshd -t
  systemctl reload sshd
}

case ${1:-} in
  all)
    base
    partition
    gpu
    samba
    tailscale_setup
    sunshine_setup
    remote_desktop
    virtual_display
    echo "Host setup done. Reboot, then run: sudo $0 migrate user@old-ip"
    ;;
  base) base ;;
  partition) partition ;;
  gpu) gpu ;;
  samba) samba ;;
  tailscale) tailscale_setup ;;
  copy|migrate) migrate "$1" "${2:-}" ;;
  remote-desktop) remote_desktop ;;
  trial) trial ;;
  service) service ;;
  sunshine) sunshine_setup ;;
  virtual-display) virtual_display "${2:-}" ;;
  virtual-display-remove) virtual_display_remove ;;
  ssh-keys-only) ssh_keys_only ;;
  *) die "usage: sudo $0 <all|copy|trial|migrate|base|partition|gpu|samba|tailscale|sunshine|virtual-display|virtual-display-remove|remote-desktop|service|ssh-keys-only>" ;;
esac
