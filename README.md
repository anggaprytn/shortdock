# ShortDock

**A physical interface for the agentic computing era.**

As software becomes autonomous, human-computer interaction must evolve beyond windows, tabs, and notifications.

ShortDock brings agents, infrastructure, automation, and ambient intelligence into a physical control surface. Information becomes glanceable. Execution becomes tactile. Feedback becomes contextual.

Less screen switching. More awareness. Direct control.

![ShortDock product visualization](docs/assets/shortdock.jpeg)

*Product visualization. This is an illustrative rendering, not an unmodified application screenshot.*

## Built for a different kind of computing

- **Awareness.** See agent activity, system health, and infrastructure state at a glance.
- **Execution.** Trigger applications, commands, and workflows through physical controls.
- **Intelligence.** Transform live data into persistent, glanceable displays.
- **Context.** Surface meaningful events temporarily, then restore the underlying interface.
- **Ownership.** Native, local-first, extensible, and independent of proprietary vendor software.

## Philosophy

Software should expand human agency, not demand more human attention.

ShortDock explores a future where the physical interface evolves alongside the intelligence behind it.

## Getting started

ShortDock is distributed as source; this repository does not include a prebuilt macOS app. It requires an Apple Silicon Mac running macOS 14 or later and the Xcode Command Line Tools.

```sh
git clone https://github.com/anggaprytn/shortdock.git
cd shortdock
zsh ./build-app.sh build/ShortDock.app
open build/ShortDock.app
```

The script creates an ad-hoc signed development build under `build/`.

## Hardware compatibility

The current target is the Mirabox Stream Dock N3 (`VID:PID 6603:1003`). Six LCD keys have been exercised. Lower buttons and rotary controls are implemented but have not been physically exercised. The device does not acknowledge image writes, so ShortDock cannot confirm what appears on its displays. [Protocol and hardware notes](docs/PROTOCOL.md)

## Architecture and extensibility

ShortDock is a native Swift app that communicates directly with USB HID. Custom Live Tiles expose a small JSON contract for local commands. Herdr Core and Tokscale are optional local integrations; neither is bundled.

- [Live Tile contract and providers](docs/live-tiles.md)
- [Coolify integration and API limits](docs/coolify-deployment-radar.md)
- [Source provenance](docs/PROVENANCE.md)

## Security and local configuration

Profiles and connection settings stay on the Mac. External API credentials are stored in macOS Keychain and excluded from portable backups. User-configured commands run as the signed-in macOS user; keyboard shortcuts may require Accessibility authorization. For Coolify, use a dedicated read-only token.

## License

ShortDock is released under the [MIT License](LICENSE).
