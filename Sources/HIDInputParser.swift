import Foundation

struct HIDInputEvent: Equatable {
    let controlID: String
    let isDown: Bool
    let label: String
}

enum HIDInputParser {
    static func parse(_ bytes: [UInt8]) -> HIDInputEvent? {
        guard bytes.count >= 11, bytes.starts(with: [0x41, 0x43, 0x4B]) else { return nil }
        let code = bytes[9]
        let state = bytes[10] != 0

        if (1...6).contains(code) {
            return HIDInputEvent(
                controlID: "key\(code)",
                isDown: state,
                label: "Key \(code) \(state ? "pressed" : "released")"
            )
        }

        // These three controls are treated as release-only according to the
        // family protocol notes; user-facing gesture support must not invent an edge.
        let auxiliary: [UInt8: String] = [0x25: "button7", 0x30: "button8", 0x31: "button9"]
        if let control = auxiliary[code] {
            return HIDInputEvent(controlID: control, isDown: true, label: "Button \(control.dropFirst(6)) pressed")
        }

        let encoderPresses: [UInt8: String] = [0x33: "knob1Press", 0x35: "knob2Press", 0x34: "knob3Press"]
        if let control = encoderPresses[code] {
            let knob = control.dropFirst(4).dropLast(5)
            return HIDInputEvent(
                controlID: control,
                isDown: state,
                label: "Knob \(knob) \(state ? "pressed" : "released")"
            )
        }

        let rotations: [UInt8: (String, String)] = [
            0x90: ("knob1CCW", "Knob 1 counterclockwise"),
            0x91: ("knob1CW", "Knob 1 clockwise"),
            0x50: ("knob2CCW", "Knob 2 counterclockwise"),
            0x51: ("knob2CW", "Knob 2 clockwise"),
            0x60: ("knob3CCW", "Knob 3 counterclockwise"),
            0x61: ("knob3CW", "Knob 3 clockwise"),
        ]
        if let (controlID, label) = rotations[code] {
            return HIDInputEvent(controlID: controlID, isDown: true, label: label)
        }
        return nil
    }
}
