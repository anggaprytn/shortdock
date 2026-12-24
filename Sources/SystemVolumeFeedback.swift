import AppKit
import CoreAudio
import Foundation

struct SystemVolumeFeedbackConfiguration: Codable, Equatable {
    var isEnabled: Bool
    var targetKey: Int

    init(isEnabled: Bool = true, targetKey: Int = 3) {
        self.isEnabled = isEnabled
        self.targetKey = min(6, max(1, targetKey))
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, targetKey
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: (try? values.decode(Bool.self, forKey: .isEnabled)) ?? true,
            targetKey: (try? values.decode(Int.self, forKey: .targetKey)) ?? 3
        )
    }
}

struct SystemVolumeFeedbackState: Equatable {
    let volumePercent: Int?
    let isMuted: Bool?

    static let unavailable = SystemVolumeFeedbackState(volumePercent: nil, isMuted: nil)

    init(volumePercent: Int?, isMuted: Bool?) {
        self.volumePercent = volumePercent.map { min(100, max(0, $0)) }
        self.isMuted = isMuted
    }
}

struct SystemVolumeFeedbackSession: Equatable {
    static let displayDuration: TimeInterval = 2

    let slot: LCDArtworkSlot
    let generation: UInt64
    private(set) var expiresAtUptime: TimeInterval

    init(slot: LCDArtworkSlot, generation: UInt64, interactionUptime: TimeInterval) {
        self.slot = slot
        self.generation = generation
        expiresAtUptime = interactionUptime + Self.displayDuration
    }

    mutating func recordInteraction(at uptime: TimeInterval) {
        expiresAtUptime = uptime + Self.displayDuration
    }

    func hasExpired(at uptime: TimeInterval) -> Bool {
        uptime >= expiresAtUptime
    }
}

/// Reads the output device's current Core Audio volume and mute controls. It
/// never writes volume, so macOS remains responsible for key increments and HUD.
enum SystemVolumeFeedbackReader {
    static func read() -> SystemVolumeFeedbackState {
        guard let device = defaultOutputDevice(),
              let scalar = readVolumeScalar(from: device) else {
            return .unavailable
        }
        return SystemVolumeFeedbackState(
            volumePercent: percent(from: scalar),
            isMuted: readMuteState(from: device)
        )
    }

    static func percent(from scalar: Float32) -> Int? {
        guard scalar.isFinite else { return nil }
        return min(100, max(0, Int((Double(scalar) * 100).rounded())))
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &device
        )
        guard status == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    private static func readVolumeScalar(from device: AudioDeviceID) -> Float32? {
        if let master = readFloatProperty(
            device: device,
            selector: kAudioDevicePropertyVolumeScalar,
            element: kAudioObjectPropertyElementMain
        ) { return master }

        // Some devices expose per-channel output controls instead of a master
        // control. The channel average is the best available actual level.
        let channels = [1, 2].compactMap { element in
            readFloatProperty(
                device: device,
                selector: kAudioDevicePropertyVolumeScalar,
                element: AudioObjectPropertyElement(element)
            )
        }
        guard !channels.isEmpty else { return nil }
        return channels.reduce(0, +) / Float32(channels.count)
    }

    private static func readMuteState(from device: AudioDeviceID) -> Bool? {
        if let master = readUInt32Property(
            device: device,
            selector: kAudioDevicePropertyMute,
            element: kAudioObjectPropertyElementMain
        ) { return master != 0 }

        let channels = [1, 2].compactMap { element in
            readUInt32Property(
                device: device,
                selector: kAudioDevicePropertyMute,
                element: AudioObjectPropertyElement(element)
            )
        }
        guard !channels.isEmpty else { return nil }
        return channels.contains(where: { $0 != 0 })
    }

    private static func readFloatProperty(
        device: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var value: Float32 = 0
        var dataSize = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }

    private static func readUInt32Property(
        device: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }
}

enum SystemVolumeFeedbackRenderer {
    private static let side: CGFloat = 64

    static func makeBitmap(state: SystemVolumeFeedbackState) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(side),
            pixelsHigh: Int(side),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        drawSpeaker(in: context, muted: state.isMuted == true || state.volumePercent == nil)

        let percentage = state.volumePercent.map { "\($0)%" } ?? "—"
        drawCenteredText(percentage, size: 21, weight: .semibold, y: 20, in: context)

        let indicator = CGRect(x: 9, y: 7, width: 46, height: 3)
        context.setFillColor(NSColor(calibratedWhite: 0.28, alpha: 1).cgColor)
        context.fill(indicator)
        if let volume = state.volumePercent, volume > 0 {
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: indicator.minX, y: indicator.minY, width: indicator.width * CGFloat(volume) / 100, height: indicator.height))
        }

        if state.isMuted == true {
            drawCenteredText("MUTED", size: 6.5, weight: .bold, y: 12, in: context)
        } else if state.volumePercent == nil {
            drawCenteredText("UNAVAILABLE", size: 5.8, weight: .medium, y: 12, in: context)
        }

        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private static func drawSpeaker(in context: CGContext, muted: Bool) {
        let speaker = CGMutablePath()
        speaker.move(to: CGPoint(x: 18, y: 48))
        speaker.addLine(to: CGPoint(x: 25, y: 48))
        speaker.addLine(to: CGPoint(x: 34, y: 42))
        speaker.addLine(to: CGPoint(x: 34, y: 59))
        speaker.addLine(to: CGPoint(x: 25, y: 53))
        speaker.addLine(to: CGPoint(x: 18, y: 53))
        speaker.closeSubpath()
        context.addPath(speaker)
        context.setFillColor(NSColor.white.cgColor)
        context.fillPath()

        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(2)
        if muted {
            context.move(to: CGPoint(x: 40, y: 44))
            context.addLine(to: CGPoint(x: 53, y: 57))
            context.move(to: CGPoint(x: 53, y: 44))
            context.addLine(to: CGPoint(x: 40, y: 57))
            context.strokePath()
        } else {
            for radius in [CGFloat(5), CGFloat(9)] {
                let start = CGPoint(x: 34 + radius * cos(-CGFloat.pi / 3), y: 50.5 + radius * sin(-CGFloat.pi / 3))
                context.beginPath()
                context.move(to: start)
                context.addArc(
                    center: CGPoint(x: 34, y: 50.5),
                    radius: radius,
                    startAngle: -CGFloat.pi / 3,
                    endAngle: CGFloat.pi / 3,
                    clockwise: false
                )
                context.strokePath()
            }
        }
    }

    private static func drawCenteredText(_ value: String, size: CGFloat, weight: NSFont.Weight, y: CGFloat, in context: CGContext) {
        let text = NSAttributedString(
            string: value,
            attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: NSColor.white,
            ]
        )
        let textSize = text.size()
        text.draw(at: CGPoint(x: (side - textSize.width) / 2, y: y))
    }
}
