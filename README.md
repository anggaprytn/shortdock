# ShortDock

**A physical interface for the agentic computing era.**

As software becomes increasingly autonomous, human-computer interaction is shifting from direct execution toward intent, supervision, and intervention.

ShortDock brings that interaction into the physical world.

Observe agent sessions. Execute workflows. Monitor systems. Switch contexts. Stay in control without constantly returning to a screen.

Native macOS. Local-first. Open source.

![ShortDock macOS control surface preview](docs/assets/shortdock.jpeg)

*Product interface preview. It illustrates the software and is not evidence of physical hardware validation.*

## Awareness

- Follow current Herdr agent status, keeping current blocked and failed sessions visible while historical failures leave the live radar.
- Follow AI usage, system, and network signals from the control surface.
- Keep Coolify deployment awareness available across pages without switching the active page.

## Execution

- Launch applications, run shell commands, and send keyboard shortcuts.
- Configure physical buttons and rotary actions across pages and profiles.

## Feedback

- Analog Clock and Calendar Dial display local macOS time and date on an LCD key.
- Show temporary Coolify completion feedback and active deployment status, then restore the latest configured artwork automatically.
- Show agent activity, telemetry, Spotify, and custom Live Tiles as adaptive LCD artwork.

## Control

- Configure each key's **Action** and **Display** independently on every page.
- Use native macOS integration and direct USB HID communication.
- Keep profiles and settings local, export portable backups, and store external API credentials in macOS Keychain.

## Getting started

ShortDock requires an Apple Silicon Mac running macOS 14 or later and the Xcode Command Line Tools. The repository distributes source; there is no prebuilt macOS app.

```sh
git clone https://github.com/anggaprytn/shortdock.git
cd shortdock
zsh ./build-app.sh build/ShortDock.app
open build/ShortDock.app
```

This creates an ad-hoc signed development build under `build/`. To prepare an installed bundle, `build-app.sh` uses a valid local Apple Development signing identity.

## Hardware and architecture

ShortDock targets the Mirabox Stream Dock N3 (`VID:PID 6603:1003`). Six LCD keys have been observed on the connected unit. Lower buttons and rotary control codes are implemented from community protocol notes but have not been physically exercised on this unit. The N3 does not acknowledge image rendering, so an accepted HID write does not confirm what appears on its display.

ShortDock is a native Swift app using AppKit, SwiftUI, Core Audio, and IOKit HID. Agent Radar reads Herdr Core's current session snapshot and event stream, persists status history separately, and drops stale and removed sessions from its live projection. Tokens Today runs the local Tokscale CLI in offline mode; neither tool is bundled. Spotify uses macOS AppleScript, Coolify uses read-only HTTPS requests, and optional network tiles probe a configured host. Profiles and connection settings stay on the Mac. External API tokens are stored in Keychain and excluded from portable backups. User-configured shell commands run as the signed-in macOS user. Keyboard shortcuts require Accessibility permission, and Spotify may request Automation access.

## Technical notes and contribution

- [Live Tile contract and provider details](docs/live-tiles.md)
- [Coolify polling, lifecycle detection, and API limitations](docs/coolify-deployment-radar.md)
- [Device protocol and hardware notes](docs/PROTOCOL.md)
- [Source provenance](docs/PROVENANCE.md)
- [v0.3.2 release notes](https://github.com/anggaprytn/shortdock/releases/tag/v0.3.2)
- [MIT License](LICENSE)

Protocol research references: [mirajazz](https://github.com/4ndv/mirajazz), [OpenDeck AKP03 / Mirabox N3](https://github.com/4ndv/opendeck-akp03), and [AJAZZ AKP03 protocol notes](https://github.com/Aiacos/ajazz-control-center/blob/develop/docs/protocols/streamdeck/akp03.md). Contributions are welcome; run `zsh ./Tools/verify-stage2.sh` before submitting code changes.
