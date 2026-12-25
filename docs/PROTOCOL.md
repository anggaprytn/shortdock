# Device protocol notes

These notes record only the fields needed for interoperability. They are based on the attached `6603:1003` device, REA's read-only artifact graph, and the public protocol references linked in `README.md`.

## Device interface

- USB vendor/product: `0x6603:0x1003`
- Manufacturer/product string: `HOTSPOTEKUSB` / `HOTSPOTEKUSB HID DEMO`
- HID interface selected by ShortDock: usage page `0xFFA0`, usage `1`
- Maximum input report: 512 bytes
- Maximum output report: 1,024 bytes
- A second boot-keyboard interface is present and is not opened by ShortDock.

## Output reports

Output uses HID report ID 0 and a 1,024-byte data payload. The data starts with `CRT 00 00`; the three-byte command starts at offset 5. Unused bytes are zero padded.

- `MOD` at offsets 5–7 with `0x33` at offset 10 selects software mode.
- `DIS` wakes the display.
- `LIG` uses offset 10 for brightness, 0–100.
- `CONNECT` is sent every 15 seconds while ShortDock owns the interface.
- `BAT` uses offsets 10–11 for JPEG byte length (big endian) and offset 12 for the one-based key index. JPEG bytes follow in zero-padded 1,024-byte reports.
- `STP` commits the queued image.

The device does not return an acknowledgement for output commands. `IOHIDDeviceSetReport` success is not proof that the device rendered an image.

## Input reports

Reports begin `ACK 00 00 OK 00 00 00`; byte 9 is the action code and byte 10 is the state for actions that report both edges. Codes `0x01`–`0x06` map to the six LCD keys. Live hardware tests captured down and up for all six keys.

Community protocol notes list lower-button codes `0x25`, `0x30`, `0x31`, encoder press codes `0x33`, `0x35`, `0x34`, and rotation codes `0x90`, `0x91`, `0x50`, `0x51`, `0x60`, `0x61`. Those controls are implemented but have not been physically exercised on this unit yet.
