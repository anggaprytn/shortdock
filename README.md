# ShortDock

ShortDock is a small, native macOS menu bar app for the connected Mirabox Stream Dock N3 family device (`6603:1003`). It uses Apple's HID APIs directly and needs no browser plugin, daemon, network service, or third-party runtime library.

## Build and open

On this Apple Silicon Mac:

```sh
cd ~/Documents/Project/shortdock
./build-app.sh
open dist/ShortDock.app
```

Profiles are saved as JSON under `~/Library/Application Support/ShortDock/Profiles`. The app stays in the menu bar when its window closes. It must remain running for macros and device keepalive.

## Use

1. Select a control in the pad diagram.
2. Choose **Keyboard shortcut**, **Open an app**, or **Run a shell command**.
3. For LCD keys, choose an image or upload text art. Images are encoded as 64 × 64 JPEG for this device.
4. Set brightness with the slider. Profiles save as you edit.

Keyboard shortcuts use macOS event posting. If macOS blocks them, add ShortDock under **System Settings → Privacy & Security → Accessibility**. ShortDock does not change that setting itself.

Shell actions run in `/bin/zsh` as the signed-in user. Configure only commands you intend to run.

## Protocol and hardware notes

The connected device reports as `HOTSPOTEKUSB HID DEMO`, USB `0x6603:0x1003`. Its vendor HID collection is on usage page `0xFFA0`, with 1,024-byte output and 512-byte input reports. The separate keyboard interface is not used by ShortDock. Device serial numbers are intentionally not recorded in repository files.

The direct Swift implementation is based on public Mirabox/AJAZZ community protocol notes and live reports from the connected device. It sends padded `CRT` frames for mode, wake, brightness, heartbeat, button-image transfer, and refresh. Input reports use the `ACK` prefix and carry an action code and state. Six LCD key press and release edges were observed on this device.

References consulted:

- [REA: Reverse Engineer Anything](https://github.com/morluto/rea) for read-only bundle and Mach-O inspection.
- [mirajazz](https://github.com/4ndv/mirajazz) for protocol versions, command framing, image transfer, and report behavior.
- [OpenDeck AKP03 / Mirabox N3](https://github.com/4ndv/opendeck-akp03) for the `6603:1003` device family and 64 × 64 rotated key image format.
- [AJAZZ Control Center AKP03 protocol notes](https://github.com/Aiacos/ajazz-control-center/blob/develop/docs/protocols/streamdeck/akp03.md) for the N3 family layout and event codes.

No vendor code, vendor image, or third-party implementation source is included in this project.

## Current scope

- Supported: the connected `6603:1003` device, six LCD keys, per-key JPEG upload, brightness, local profiles, keyboard shortcuts, app launching, shell actions, reconnect, and menu bar runtime.
- Community-documented but not yet verified on this unit: the three lower buttons and knob press/rotation codes.
- Device writes have no protocol acknowledgement. A successful HID write proves the OS accepted the report; visible screen rendering still needs hardware observation.
- Macros live in ShortDock on the Mac; the device does not store macro actions. Keep ShortDock running in the menu bar.
