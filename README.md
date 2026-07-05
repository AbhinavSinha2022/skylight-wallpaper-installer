# Skylight Wallpaper Installer

Turns [cpaczek/skylight](https://github.com/cpaczek/skylight) — a live
ADS-B aircraft/sky display — into an always-on desktop wallpaper on macOS
or Windows. One Docker Compose stack runs the server; a small native app
renders it behind your desktop icons and above your usual wallpaper image.
Everything restarts automatically at login and after crashes.

![Skylight live wallpaper — real aircraft, satellites, and stars rendered in real time](assets/screenshot.png)

Free end to end: no paid apps, no API keys, no account required. Uses the
free [airplanes.live](https://airplanes.live/) API and, optionally, a free
Cloudflare Quick Tunnel for a public URL.

## Why these particular defaults exist

This installer's default radius (20 miles) and poll interval (15 seconds)
aren't arbitrary — they encode two real incidents from building this:

1. **A radius under ~5 miles shows nothing.** Centered tightly on an
   airport, almost everything in range is ground traffic (taxiing/parked
   aircraft), and the app's `hideOnGround` filter removes it — leaving 0-1
   aircraft visible at any instant. `install.sh`/`install.ps1` reject a
   radius that small (`Assert-RadiusMiles` / `validate_radius_miles`).
2. **Polling every 1 second (the app's own default) gets your IP
   rate-limited by airplanes.live**, especially with two instances sharing
   one IP (e.g. this wallpaper plus a separate dev copy). Once banned, nothing
   renders until the ban clears — there's no way to force that from your
   side. The installer defaults to 15s and refuses anything under 5s
   (`Assert-PollMs` / `validate_poll_ms`).

See `tests/macos/common.bats` and `tests/windows/Common.Tests.ps1` for the
regression tests that encode these.

## macOS

**Prerequisites:** Xcode Command Line Tools (`xcode-select --install`), and
either [Rancher Desktop](https://rancherdesktop.io/) or
[Docker Desktop](https://www.docker.com/products/docker-desktop/) (both
free).

```bash
cd macos
./install.sh --lat 40.7128 --lon -74.0060 --location-name "New York"
# add --tunnel for a public URL, --radius/--poll-ms/--port to override defaults
```

Safe to re-run — it re-applies config and restarts the stack in place.
Verified end-to-end on macOS (Sequoia/Tahoe, Apple Silicon): fresh install,
config apply, launchd auto-start, and full uninstall/rollback all ran and
were checked against real output on this machine — see the commit history
for the two real bugs this caught and fixed (a Swift top-level scoping
error, and a launchd-label collision with an unrelated existing setup).

```bash
./uninstall.sh --purge   # stops everything, tears down Docker, removes the install dir
```

## Windows

**Prerequisites:** [Docker Desktop](https://www.docker.com/products/docker-desktop/)
with the WSL2 backend, Git for Windows, Microsoft Edge (ships with Windows).

```powershell
cd windows
.\install.ps1 -Lat 40.7128 -Lon -74.0060 -LocationName "New York"
# add -Tunnel for a public URL, -RadiusMiles/-PollMs/-Port to override defaults
```

```powershell
.\uninstall.ps1 -Purge
```

### Windows caveat — please read

**This was written and developed on macOS; I have no Windows machine to run
it on.** What *is* verified:

- All the validation/templating/ID logic in `windows/lib/Common.psm1` runs
  via PowerShell 7 (`pwsh`) on macOS with a Pester test suite — 14/14
  passing (`scripts/test.sh`).
- `install.ps1`, `uninstall.ps1`, and `Set-BrowserWallpaper.ps1` all parse
  cleanly with PowerShell's own parser, and the embedded C# P/Invoke
  declarations in the wallpaper script compile successfully.

What is **not** verified, because it needs real Windows:

- Docker Desktop / WSL2 detection and `docker compose` behavior on Windows
  paths.
- `Register-ScheduledTask` / logon-trigger behavior.
- The WorkerW-reparenting wallpaper trick (`Set-BrowserWallpaper.ps1`) —
  this is a well-known technique (the same one third-party wallpaper
  engines use), implemented carefully, but I have not seen it run.

If you try this on Windows, please open an issue with what broke — that's
the fastest way to turn this into something as solid as the macOS side.

## How it works

- **Server**: the Skylight repo's own `Dockerfile`, built and run via
  Docker Compose (`shared/compose.yaml.template`), so both platforms share
  one code path and one battle-tested config.
- **Wallpaper**:
  - macOS: a small Swift/Cocoa/WebKit app (`macos/wallpaper/`) that opens a
    borderless `NSWindow` per screen at `desktopIconWindow - 1` — above the
    system wallpaper, below icons and all normal windows. Handles
    multi-monitor and mixed-DPI setups.
  - Windows: `windows/wallpaper/Set-BrowserWallpaper.ps1` launches Edge in
    app mode and reparents its window into the desktop's `WorkerW` layer.
- **Auto-start / crash recovery**: `launchd` (macOS) / Scheduled Tasks
  (Windows), namespaced per install directory (`compute_install_id` /
  `Get-InstallId`) so this installer can never collide with — or
  accidentally overwrite — an unrelated existing setup on the same machine.
- **Remote access** (optional, `--tunnel` / `-Tunnel`): a free Cloudflare
  Quick Tunnel container, forced to HTTP/2 (some networks block the default
  QUIC transport), with a wildcard host-allowlist entry for the
  `*.trycloudflare.com` hostname it's assigned on each restart.

## Repo layout

```
macos/
  install.sh, uninstall.sh, lib/common.sh
  launchd/*.plist.template
  wallpaper/skylight-wallpaper.swift, Info.plist.template
windows/
  install.ps1, uninstall.ps1, lib/Common.psm1
  wallpaper/Set-BrowserWallpaper.ps1
shared/
  compose.yaml.template   # one Docker Compose config, both platforms
tests/
  macos/common.bats, windows/Common.Tests.ps1
scripts/test.sh           # runs both suites
```

## Changing settings later

Both installers expose the running config over HTTP — no reinstall needed:

```bash
curl -X POST http://127.0.0.1:3000/api/config \
  -H 'Content-Type: application/json' -d '{"radiusMiles": 30}'
```

```powershell
Invoke-RestMethod http://127.0.0.1:3000/api/config -Method Post `
  -ContentType application/json -Body '{"radiusMiles": 30}'
```

## License

Installer scripts in this repo: MIT. Skylight itself is a separate project
under its own license — see [cpaczek/skylight](https://github.com/cpaczek/skylight).
