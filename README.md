# arr-stack

My media stack: Gluetun (ProtonVPN) + qBittorrent, Prowlarr, FlareSolverr, Radarr, Sonarr, and Jellyfin, run by Podman as systemd services (Quadlet files in `quadlet/`).

## Bringing it up on a new machine

On Nautilus (Bazzite), `nautilus-setup.sh` does the work: see [Nautilus host setup](#nautilus-host-setup). Coming from the NUC, `migrate` brings `.env` and app state with it, so the steps below are only for a fresh start.

1. `sudo ./nautilus-setup.sh all`, then reboot.
2. `cp .env.example .env` and fill it in:
   - `WIREGUARD_PRIVATE_KEY` — ProtonVPN account > Downloads > WireGuard configuration.
   - `LAN_SUBNET` — your local subnet, so the qBittorrent WebUI only stays reachable from LAN.
   - `MEDIA_ROOT` — where movies/shows/torrents live. Point this at an existing library if you have one; otherwise `./data` works fine.
   - `CONFIG_ROOT` — where per-app state lives (databases, caches, ...). Defaults to `./config`. On Nautilus it's `/var/home/quidmonkey/config`, outside the repo.
   - `JELLYFIN_URL` — the LAN address clients will use to reach Jellyfin.
3. `sudo ./nautilus-setup.sh service`
4. One-time setup per machine (this is app state, not stored in this repo):
   - **Prowlarr** (`:9696`) — add indexers, add FlareSolverr as an indexer proxy (`http://flaresolverr:8191/`), connect Radarr/Sonarr as apps.
   - **Radarr/Sonarr** (`:7878` / `:8989`) — add root folders under `/data`, add qBittorrent as a download client (host `gluetun`, port `8080`). On the qBittorrent client, leave **Remove Completed** on (Settings > Download Clients), so finished torrents are cleaned up after import.
   - **qBittorrent** (`:8080`) — enable "Bypass authentication for clients on localhost" in WebUI settings, so `port-sync.sh` can push the forwarded VPN port automatically. Also set:
     - Options > Downloads: **untick "Keep incomplete torrents in"**, and set Default Save Path to `/data/torrents`. (With the temp path on, removed or stalled torrents leave full-size files stranded in `torrents/incomplete`, where Sonarr/Radarr never import them. This once ate ~240G.)
     - Options > BitTorrent: set a seeding limit (ratio/time) with action **Remove torrent**, so finished torrents don't accumulate.
   - **Jellyfin** (`:8096`) — run the setup wizard, add `/data/media` as a library.

## A couple of things worth knowing

- `config/` and `data/` are gitignored except for `.gitkeep`s and `port-sync.sh` — everything else in there is per-machine app state (databases, caches, downloaded media), not setup worth versioning.
- After editing `.env` or a file in `quadlet/`, run `sudo ./nautilus-setup.sh service` again.
- Day to day: `sudo systemctl stop arr-stack.target` (or `start`), `sudo systemctl restart radarr`, `journalctl -u gluetun -f`. Update images with `sudo podman auto-update`.
- `port-sync.sh` is what Gluetun calls whenever ProtonVPN hands out a new forwarded port; it pushes that port into qBittorrent so seeding keeps working after a VPN reconnect.
- Keep `MEDIA_ROOT` on a single filesystem. Sonarr/Radarr import by hardlink from `torrents/` into `media/`, so a seeding file costs no extra space. Splitting them across disks turns every import into a full copy.
- If the disk fills up, check `du -h --max-depth=2 $MEDIA_ROOT/torrents | sort -rh | head` first. Files with a hardlink count of 1 (`find torrents -type f -links 1`) were never imported.
- Jellyfin gets the Nvidia GPU through CDI (`nvidia.com/gpu=all`), which needs nvidia-container-toolkit on the host. Set Dashboard > Playback > Transcoding to **Nvidia NVENC**. Drop the `AddDevice` line on a machine without an Nvidia GPU.
- Steam's debugging port is also 8080. It only clashes with the qBittorrent WebUI if Decky is installed.

## DNS and ad blocking

The router handles this, not this machine, so rebooting here doesn't take the house offline. Router setup (ASUS):

- **WAN DNS:** `94.140.14.15` and `94.140.15.16` (AdGuard Family: blocks ads and adult sites).
- **LAN > DHCP Server:** DNS Server 1 and 2 blank, so clients use the router.
- Optional: DNS Director, for devices with hard-coded DNS.

iPhones with iCloud Private Relay skip local DNS in Safari. Turn off Settings > Wi-Fi > (i) > **Limit IP Address Tracking** for the home network.

## Remote Desktop and Moonlight

Set up once with a monitor attached. Test with the monitor unplugged: with both it and the dummy plug connected, Remote Desktop failed (`no more input formats`) and games opened on the other screen.

**Remote Desktop:** System Settings > Remote Desktop, start at login. Port 3389.

**Sunshine**

1. `ujust setup-sunshine enable-flatpak`. It asks for your password several times, and its errors about the rules file are expected.
2. `systemctl --user enable --now app-dev.lizardbyte.app.Sunshine`
3. `sudo ./nautilus-setup.sh sunshine` installs the controller rules, sets screen capture, turns off the tray pop-ups and adds Steam Big Picture.
4. Allow the screen-sharing prompt for the dummy display, then make your account at `https://localhost:47990`. If the page doesn't load, the prompt is still waiting.

**Moonlight on the Steam Deck**

1. In Desktop Mode, install Moonlight from Discover and pair it with `nautilus`. Enter the PIN at `https://<nautilus-ip>:47990`, by IP address, not name.
2. In Steam: Games > Add a Non-Steam Game, and tick Moonlight.
3. In Gaming Mode, give it the **Gamepad With Joystick Trackpad** controller layout and start **Steam Big Picture**.

Steam + X opens the keyboard. Start + Select + L1 + R1 leaves the stream.

**Steam Remote Play** didn't work for Halo: Campaign Evolved (sound, no picture), even with `-pipewire` and the in-game overlay off. Use Moonlight.

If a game shows the taskbar, set the panel to Auto hide (Show Panel Configuration > Visibility).

## Jellyfin away from home

Tailscale runs on the host, so nothing is forwarded on the router.

1. `sudo ./nautilus-setup.sh all` (or just `tailscale`) prints a login URL. Open it.
2. In the Tailscale admin console, disable key expiry for `nautilus`, so it doesn't drop off after a few months.
3. On the iPhone, install Tailscale, sign in to the same account and connect.
4. In the Jellyfin app, use `http://nautilus:8096` (MagicDNS). This works at home too while Tailscale is on.

## Nautilus host setup

Two commands, run in a terminal. They stop to ask before anything risky and can be run again.

```
sudo ./nautilus-setup.sh all       # then reboot
sudo ./nautilus-setup.sh migrate   # optionally: migrate user@nuc-address
```

After that, powering on is enough: the stack starts at boot without a login, and KDE logs in by itself and starts Steam. The idle screen lock is off, so anyone at the keyboard can use the desktop.

`all` turns off sleep, turns on SSH and KDE auto-login, opens the firewall, makes the 800 GB media partition, checks that containers can use the GPU, sets up the Samba share and joins Tailscale.

To copy ahead of time without touching the NUC's stack, run `sudo ./nautilus-setup.sh copy`. It starts nothing here, and `migrate` later only transfers what changed. Then `sudo ./nautilus-setup.sh trial` starts everything except the VPN and qBittorrent, so you can test while the NUC keeps running. Settings changed during a trial are replaced by the next copy.

`migrate` stops the stack on the NUC (AdGuard keeps running), copies config and media, writes `.env`, starts everything here and checks that qBittorrent is using the VPN.

Each part also runs alone: `base`, `partition`, `gpu`, `samba`, `tailscale`, `service`, `sunshine`. Once your other devices' keys are in `authorized_keys`, `ssh-keys-only` turns off SSH password login.
