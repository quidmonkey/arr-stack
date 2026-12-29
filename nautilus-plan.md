# Nautilus plan: media server + game streaming

Move this stack from the Intel NUC to Nautilus, add game streaming, and retire the NUC. The Firebat's side is in the `nautilus` branch of the `firebat` repo.

Written 2026-12-29. It replaces the November 2026 Nautilus setup (D4-320 DAS, Podman, Immich, Navidrome, Audiobookshelf), which ended at commit `4c1ffce`. Items marked **(verify)** need checking on the hardware.

Hardware: Ryzen 5800X3D, RTX 4070 Ti (12 GB), 32 GB DDR4, 2 TB SSD. Headless, wired straight to the router.

## Decisions

- **Bazzite-DX, KDE, Nvidia image.** DX includes Docker, so this compose file carries over. Not Gaming Mode: it is beta on Nvidia, the stable Sunshine Flatpak can't capture it, and KDE's RDP can't share it. Steam Big Picture covers the couch.
- **Auto-login to KDE.** RDP and Sunshine need a logged-in session, and KDE can't start one over RDP yet (planned for Plasma 6.9). The desktop is unlocked after every boot.
- **No disk encryption passphrase.** It would stop unattended reboots.
- **DNS moves to the router**, so reboots here don't take the house offline.
- **Storage: 800 GB games, 800 GB media.** The rest is for the OS and free space. Media gets its own partition, which enforces the limit and can be kept through an OS reinstall. `torrents/` and `media/` both live on it so hardlinks keep working, and both count toward the 800 GB. One disk means no redundancy.

## 1. Before the install

- [ ] Back up anything worth keeping on the gaming PC. The install erases it.
- [ ] On the NUC, run `sudo du -sh` on the media and config folders. Media must fit in 800 GB with room to grow; prune first if not.
- [ ] Reserve an IP for Nautilus: LAN > DHCP Server > Manually Assigned IP.
- BIOS was done 2026-11-21: D.O.C.P. DDR4-3200, Restore AC Power Loss on, ErP Ready off.

## 2. Move DNS to the router

- [ ] WAN DNS: `94.140.14.15` and `94.140.15.16` (AdGuard Family). Tested 2026-12-29: both block ads and adult sites.
- [ ] LAN > DHCP Server: DNS Server 1 and 2 blank, so clients use the router.
- [ ] Optional: DNS Director for devices with hard-coded DNS **(verify the options on the ET12)**.
- [ ] Reconnect a client and confirm `doubleclick.net` and an adult site are both blocked. The NUC blocks only ads today.
- [ ] Leave AdGuard running on the NUC until step 7, as rollback.

This gives up custom blocklists and per-device stats, and AdGuard sees the household's DNS queries.

## 3. Install Bazzite

Use a real monitor and keyboard, with the dummy plug **out**.

- [ ] Install Bazzite-DX (KDE, Nvidia), hostname `nautilus`.
- [ ] Leave 800 GB for a separate btrfs partition mounted at `/var/mnt/media`.
- [ ] Turn off sleep: `sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target`
- [ ] Turn on KDE auto-login.
- [ ] Check Docker works: `docker run --rm hello-world`.

## 4. Remote access

Three ways in, so one failing doesn't lock you out:

1. **SSH:** enable `sshd`, add your keys, then turn off password login.
2. **RDP:** System Settings > Remote Desktop. Enable it, start automatically, lock when the last client disconnects.
3. **Moonlight:** Bazzite Portal > Sunshine > Enable, then pair a client. If KDE asks to share the screen, allow and remember it **while the monitor is still attached**.

- [ ] Firewall: open SSH, `3389/tcp`, `445/tcp`, Sunshine (`47984-47990/tcp`, `48010/tcp`, `47998-48000/udp`) and Steam Remote Play (`27031-27036/udp`, `27036-27037/tcp`). No port forwards on the router.
- [ ] Remove the monitor and keyboard, then fit the 4K 120 Hz HDMI dummy plug. Confirm 4K60, 4K120 and 1440p are offered, and note whether HDR is. Fallback: Bazzite Portal > Setup Virtual Monitor.
- [ ] If RDP and Moonlight both fail, SSH in and run `sudo systemctl restart display-manager`. This closes anything open on the desktop.
- [ ] **Acceptance test:** reboot with only power, Ethernet and the dummy plug. SSH, RDP and Moonlight must all connect. Repeat after pulling the power.

RDP and Moonlight share one desktop, so maintenance and gaming can't happen at the same time.

## 5. Changes to this repo

- [ ] `docker-compose.yml`: remove `adguardhome`.
- [ ] `docker-compose.yml`: replace Jellyfin's `/dev/dri` with the Nvidia GPU. Check that nvidia-container-toolkit is in the image **(verify)**.
- [ ] Bind mounts: add SELinux `:z` labels to this stack's own folders if containers get permission errors **(verify)**. Never on system paths.
- [ ] `.env`: `MEDIA_ROOT=/var/mnt/media`, a new `CONFIG_ROOT`, `LAN_SUBNET=192.168.50.0/24`, and `JELLYFIN_URL` set to Nautilus.
- [ ] systemd unit: add `RequiresMountsFor=/var/mnt/media`, so nothing writes to the OS partition if the mount fails.
- [ ] README: replace the AdGuard section with the router setup, and the iGPU note with Nvidia.
- [ ] Port 8080: Steam's debugging port (used by Decky) can clash with the qBittorrent WebUI. Only matters if Decky is installed.

## 6. Migrate

- [ ] Stop the stack on the NUC, **except AdGuard** if step 2 isn't finished. Never run both stacks: they share a WireGuard key, and live databases don't copy safely.
- [ ] Copy `.env`, the config folder (`/home/quidmonkey/config`) and the media folder using `rsync -aH`. Without `-H`, every seeding file takes up double the space.
- [ ] Start the stack. Paths inside the containers don't change, so Radarr, Sonarr and Jellyfin should keep their libraries.
- [ ] qBittorrent: confirm its public IP is the VPN's, not yours.
- [ ] Radarr/Sonarr: set a minimum free space, so a full partition doesn't break downloads.
- [ ] Jellyfin: switch transcoding to NVENC, force a transcode, and confirm it shows in `nvidia-smi`.
- [ ] Install the systemd unit so the stack starts at boot.
- [ ] Samba: share `/var/mnt/media/media` read-only with its own user. Writes from outside would confuse Radarr/Sonarr.
  - Check whether Samba is already in the image before layering it **(verify)**.
  - SELinux: `sudo setsebool -P samba_export_all_ro on`. Don't relabel the files, because the containers use them too.
- [ ] Keep Steam games on the main partition, under 800 GB. Nothing enforces this one.

Test each streaming client:

- [ ] Steam Machine and Steam Deck: Steam Remote Play or Moonlight. RDP from the Steam Machine.
- [ ] Apple TV 4K: Moonlight or Steam Link, 4K60.
- [ ] LG C2: Moonlight's unofficial webOS port, through Developer Mode. There is no Steam Link app for it.
- [ ] iPhones: Moonlight or Steam Link.

## 7. Retire the NUC

- [ ] Confirm nothing still uses `192.168.50.143`: router DNS, Jellyfin apps, bookmarks.
- [ ] After two clean weeks on Nautilus, power the NUC off for a week.
- [ ] Wipe it, and remove its DHCP reservation.
