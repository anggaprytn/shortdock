# ShortDock

ShortDock is a native macOS command deck for the Mirabox Stream Dock N3. Configure its LCD keys, physical controls, profiles, and Mac actions in one local app.

![ShortDock configuration window](docs/assets/shortdock.jpeg)

## Requirements

- Apple Silicon Mac running macOS 14 or later
- Xcode Command Line Tools (Swift compiler and Apple frameworks)
- Mirabox Stream Dock N3 (`VID:PID 6603:1003`) for hardware control
- Tokscale CLI for the optional Tokens Today live tile

ShortDock uses macOS AppKit, SwiftUI, and HID APIs. It has no bundled third-party runtime dependencies or background service. Tokens Today uses an already installed Tokscale CLI when that live tile is enabled. The optional Network tile makes a short TCP connection to its configured RTT target about every 15 seconds while visible.

## Capabilities

- Configure three pages of six LCD keys with custom actions, images, and text art.
- Show Spotify album art in a Spotify Now Playing Live Tile while keeping each key's action and static fallback artwork separately configurable.
- Show local Tokscale daily token totals on a minimal Live Tile.
- Show native CPU, RAM, and system volume utilization on a System Stats Live Tile.
- Show upload, download, and TCP round-trip time on a Network Live Tile.
- Turn a local JSON command into a custom Live Tile with a validated preview.
- Map B7–B9 to their matching pages or keep their existing custom actions; rotary mappings stay global.
- Set each knob to Spotify, System Volume, Workspace Navigation, or Custom, and apply the recommended three-knob setup in one click.
- Use native macOS media keys for Spotify and System Volume so the system keeps its own volume increments, boundaries, and HUD.
- Temporarily show the actual system volume on a configurable LCD key, with Key 3 as the default target.
- Assign keyboard shortcuts, app launches, or bounded shell commands to controls.
- Adjust display brightness and keep local profiles in `~/Library/Application Support/ShortDock/Profiles`.
- Run in the menu bar, detect reconnects, and continue macros while the app is open.

The lower buttons and rotary controls are implemented from community protocol notes but have not been verified on this unit. The device does not acknowledge image rendering; a successful HID write alone cannot confirm what appears on its display.

## Tokens Today live tile

Enable **Tokens Today** in an LCD key's inspector. ShortDock runs Tokscale's local JSON report with `--today --offline`, so daily boundaries follow Tokscale's configured local bucket timezone and the report does not request network data. The tile refreshes every 60 seconds while its page is active and the N3 is connected. It uses Tokscale's supported client IDs together, independent of Tokscale's personal default client filter.

ShortDock looks for `tokscale` on `PATH`, common Homebrew/Bun locations, and Tokscale's Bun package cache. Set `SHORTDOCK_TOKSCALE_PATH` to an executable path when it is installed elsewhere. A valid empty report displays `0`; a missing or failing CLI displays unavailable data, and later failures preserve the last value with a stale label.

## Spotify Now Playing live tile

Choose **Spotify Now Playing** in an LCD key's Display selector. ShortDock reads the installed Spotify AppleScript dictionary for player state, track ID, title, artist, album, and artwork URL. It does not use Spotify Web API credentials or launch Spotify to collect metadata. The key's Action selector stays independent, and its configured static artwork remains the fallback when Spotify is stopped or closed, Automation access is denied, or album art is unavailable.

The shared Spotify provider polls every 2.5 seconds only while at least one configured key is on the active page and the N3 is connected. Playing uses full-bleed 64 × 64 album art; paused keeps the same art with a small pause mark. Track and artist metadata appear in the application inspector, outside the LCD. Artwork requests are limited to Spotify image hosts, 2 MB, 4 seconds, and 4096 × 4096 pixels. Successful covers use a bounded 16-entry, 8 MB in-memory cache; failed requests retry after 20 seconds. Repeated frames pass through the existing fingerprint deduplication and serialized HID path.

## Custom Live Tile

Choose **Custom Live Tile** in an LCD key's Display selector, enter a local command, then select **Test command** to validate and save it. Commands print a single version 1 JSON object to standard output. Custom tiles refresh only while their page is active and the device is connected; see [the contract and local examples](docs/live-tiles.md).

## System Stats live tile

Choose **System Stats** in an LCD key's Display selector to show CPU, RAM, and SSD utilization. Each key can show all three metrics or a subset. Semantic warning and critical colors are optional and configurable per key; monochrome is the default. Press actions remain independent of display settings.

CPU and RAM use native Mach counters sampled every two seconds. CPU utilization is calculated from busy and total counter deltas. RAM utilization follows macOS memory accounting: it includes active, inactive, speculative, wired, and compressed pages, then subtracts purgeable and file-backed pages that macOS can reclaim. This utilization percentage is distinct from the system's memory-pressure level.

SSD utilization is the percentage of total blocks unavailable to unprivileged processes on `/System/Volumes/Data`, the writable primary system data volume. The disk sample refreshes every 60 seconds. This reports volume capacity use, not SSD health or wear. Multiple System Stats keys share one native sampler, and sampling stops when no System Stats key is on the active page or the N3 is disconnected.

## Network live tile

Choose **Network** in an LCD key's Display selector and set the **TCP RTT target** host. The key shows upload, download, and a TCP connection time to that host on a black 64 × 64 display. Native macOS 64-bit interface counters are sampled once per second; RTT is checked about every 15 seconds with a bounded timeout. The probe uses TCP port 443 and closes immediately after the handshake. The display distinguishes a measured zero, unavailable baseline, stale last value, and disconnected interface.

The sampler uses active Ethernet interface counters and selects a VPN tunnel when one is up, so encrypted VPN traffic is not added to its tunnel payload a second time. Loopback and unrelated virtual interfaces are excluded. Counter resets, interface changes, and sampling gaps longer than five seconds reset the rate baseline. Like the other live tiles, Network sampling runs only when the device is connected and the tile is on the active page; it uses the shared Live Tile scheduler and serialized LCD output path.

## Build and install

```sh
git clone https://github.com/anggaprytn/shortdock.git
cd shortdock
zsh ./build-app.sh
open "$HOME/Applications/ShortDock.app"
```

`~/Applications/ShortDock.app` is the canonical daily application. Running `build-app.sh` without a path prepares that bundle. Development and verification copies belong under `build/`, not in the installed app location.

ShortDock stays active in the menu bar when its window closes. Keyboard shortcut actions require keyboard event-posting access through **System Settings → Privacy & Security → Accessibility**. Spotify playback actions use Spotify's AppleScript commands and may request Automation access to Spotify. System volume and mute use Core Audio directly. Shell actions run in `/bin/zsh` as your macOS user, with a configurable timeout and cancellation.

## Development

```sh
zsh ./Tools/verify-stage2.sh
zsh ./build-app.sh build/artifacts/ShortDock.app
```

Protocol research and provenance are documented in [PROTOCOL.md](PROTOCOL.md) and [PROVENANCE.md](PROVENANCE.md). ShortDock is licensed under the [MIT License](LICENSE).
