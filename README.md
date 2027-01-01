# arr-stack

My media stack: Gluetun (ProtonVPN) + qBittorrent, Prowlarr, FlareSolverr, Radarr, Sonarr, and Jellyfin, run by Podman as systemd services (Quadlet files in `quadlet/`).

## Bringing it up on a new machine

On Nautilus (Bazzite), `nautilus-setup.sh` does the work: see [REBUILD.md](REBUILD.md). `migrate` brings `.env` and app state with it, so the steps below are only for a fresh start.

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

`sudo ./nautilus-setup.sh all` sets up both (`sunshine` and `remote-desktop` run them alone). Use them with the monitor unplugged, so the virtual display is the only screen: with two screens, Remote Desktop failed (`no more input formats`) and games opened on the other one.

- **Remote Desktop:** port 3389, sign in with your PC account.
- **Sunshine:** web page at `https://localhost:47990`. If it doesn't load, KDE is waiting for you to allow screen sharing on the desktop.

**Virtual display:** Sunshine streams from a software monitor, so no dummy plug is needed. `all` sets it up on an empty DisplayPort (`virtual-display` does it alone); reboot afterwards. `virtual-display-remove` undoes it. If a boot shows no picture, pick the second entry in the boot menu first.

**Display mode per device:** set the resolution and frame rate in Moonlight on each device. While it streams, Sunshine switches the display to match (`config/sunshine/display-mode.py`), then switches back. 1280x800 at 90 Hz, 1440p at 120 Hz and 4K at 60 Hz work; 4K at 120 Hz and HDR don't. All devices share the one display.

**Controllers:** Sunshine picks the emulated pad from the type each client reports. A DualSense should stay a DualSense; the Steam Controller and Steam Deck controls appear as an Xbox pad. By default, Sunshine treats any pad with a gyro as a DualSense, so the script turns that off (`motion_as_ds4`, `touchpad_as_ds4`). The host gets no gyro from Xbox pads: for gyro aiming, map it to mouse in Steam Input on the client. Not yet tested with a controller; the LG C2 is untested too.

**Moonlight on the Steam Deck**

1. In Desktop Mode, install Moonlight from Discover and pair it with `nautilus`. Enter the PIN at `https://<nautilus-ip>:47990`, by IP address, not name.
2. In Steam: Games > Add a Non-Steam Game, and tick Moonlight.
3. In Gaming Mode, give it the **Gamepad With Joystick Trackpad** controller layout and start **Steam Big Picture**.

**Pairing another device:** start pairing in Moonlight, then run `./moonlight-pair.sh <pin> appletv` on Nautilus, over SSH if you like. It saves your Sunshine login in `~/.config/moonlight-pair.curlrc` the first time.

Steam + X opens the keyboard. Start + Select + L1 + R1 leaves the stream.

**Steam Remote Play** didn't work for Halo: Campaign Evolved (sound, no picture), even with `-pipewire` and the in-game overlay off. Use Moonlight.

If a game shows the taskbar, set the panel to Auto hide (Show Panel Configuration > Visibility).

## Jellyfin away from home

Tailscale runs on the host, so nothing is forwarded on the router.

1. `sudo ./nautilus-setup.sh tailscale` (part of `all`) prints a login URL. Open it.
2. In the Tailscale admin console, disable key expiry for `nautilus`, so it doesn't drop off after a few months.
3. On the iPhone, install Tailscale, sign in to the same account and connect.
4. In the Jellyfin app, use `http://nautilus:8096` (MagicDNS). This works at home too while Tailscale is on.

## Nautilus host setup

See [REBUILD.md](REBUILD.md) for a new machine. `nautilus-setup.sh` does the steps that need root; run it from your desktop session.

| Command | What it does |
|---|---|
| `all` | Sleep off, SSH, auto-login, firewall, media partition, GPU, Samba, Tailscale, Sunshine, Remote Desktop |
| `migrate user@old-ip` | Stops the old PC's stack, copies everything and starts it here |
| `copy user@old-ip`, then `trial` | Test here while the old PC keeps running |
| `service` | Applies changes to `.env` or `quadlet/` and restarts the stack |
| `ssh-keys-only` | Turns off SSH password login |

Each part of `all` also runs alone: `base`, `partition`, `gpu`, `samba`, `tailscale`, `sunshine`, `remote-desktop`.
