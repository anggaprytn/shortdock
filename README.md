# ShortDock

ShortDock is a native macOS command deck for the Mirabox Stream Dock N3. Configure its LCD keys, physical controls, profiles, and Mac actions in one local app.

![ShortDock configuration window](docs/assets/shortdock.jpeg)

## Requirements

- Apple Silicon Mac running macOS 14 or later
- Xcode Command Line Tools (Swift compiler and Apple frameworks)
- Mirabox Stream Dock N3 (`VID:PID 6603:1003`) for hardware control

ShortDock uses macOS AppKit, SwiftUI, and HID APIs. It has no third-party runtime dependencies, background service, or network requirement.

## Capabilities

- Configure three pages of six LCD keys with custom actions, images, and text art.
- Map B7–B9 to their matching pages or keep their existing custom actions; rotary mappings stay global.
- Assign keyboard shortcuts, app launches, or bounded shell commands to controls.
- Adjust display brightness and keep local profiles in `~/Library/Application Support/ShortDock/Profiles`.
- Run in the menu bar, detect reconnects, and continue macros while the app is open.

The lower buttons and rotary controls are implemented from community protocol notes but have not been verified on this unit. The device does not acknowledge image rendering; a successful HID write alone cannot confirm what appears on its display.

## Build and install

```sh
git clone https://github.com/anggaprytn/shortdock.git
cd shortdock
zsh ./build-app.sh "$HOME/Applications/ShortDock.app"
open "$HOME/Applications/ShortDock.app"
```

ShortDock stays active in the menu bar when its window closes. Keyboard shortcut actions may require enabling ShortDock in **System Settings → Privacy & Security → Accessibility**. Shell actions run in `/bin/zsh` as your macOS user, with a configurable timeout and cancellation.

## Development

```sh
zsh ./Tools/verify-stage2.sh
zsh ./build-app.sh build/ShortDock.app
```

Protocol research and provenance are documented in [PROTOCOL.md](PROTOCOL.md) and [PROVENANCE.md](PROVENANCE.md). ShortDock is licensed under the [MIT License](LICENSE).
