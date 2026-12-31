# Rebuilding Nautilus on new hardware

Assumes an Nvidia GPU with an empty DisplayPort, and KDE. No dummy plug is needed. `nautilus-setup.sh` does the rest.

**Before:** push this repo, and keep the old PC running. If you ran `ssh-keys-only` on it, add the new PC's SSH key to its `authorized_keys` first.

## By hand

1. **BIOS:** power on when AC returns (ErP off), and the memory profile.
2. **Install Bazzite** (KDE, Nvidia). Create your user with the same name. Sign in to Steam.
3. **Router:** reserve an IP for the new PC's Ethernet MAC address.
4. Plug in Ethernet, and a monitor. Clone this repo to the same path as on the old PC.

## Script

```
sudo ./nautilus-setup.sh all                  # then reboot
sudo ./nautilus-setup.sh migrate user@old-ip
```

It asks you to confirm the partitioning, to log in to Tailscale, and for a Samba password. On a fresh setup it also asks for a Sunshine login; `migrate` then replaces that with the old one, along with paired devices.

## Afterwards

1. Tailscale admin console: disable key expiry, and remove the old machine.
2. Unplug the monitor, reboot, then connect with Moonlight, Remote Desktop (your PC login) and a Jellyfin app. If Moonlight shows nothing, connect with Remote Desktop and allow Sunshine's screen sharing request.
3. Download a show and check it appears in Jellyfin.
4. `sudo ./nautilus-setup.sh ssh-keys-only`
5. Reinstall your games.

Point Jellyfin apps at the new IP, or give the new PC the old one's reservation once the old PC is off.

## Starting without an old PC

Skip `migrate`. Copy `.env.example` to `.env`, fill it in, run `sudo ./nautilus-setup.sh service`, then follow the one-time app setup in the README.
