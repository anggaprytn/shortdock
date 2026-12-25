import AppKit
import CoreGraphics
import Foundation

struct AnalogClockArtworkRenderer {
    private static let side = 64
    private static let rasterScale: CGFloat = 4
    private static let center = CGPoint(x: 32, y: 32)
    private static let outerMarkerRadius: CGFloat = 25.2
    private static let cardinalMarkerInnerRadius: CGFloat = 22.0
    private static let secondaryMarkerInnerRadius: CGFloat = 23.2

    static func makeBitmap(at date: Date = Date(), calendar: Calendar = .current) -> NSBitmapImageRep? {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return makeBitmap(hour: components.hour ?? 0, minute: components.minute ?? 0)
    }

    static func makeBitmap(hour: Int, minute: Int) -> NSBitmapImageRep? {
        guard let context = makeContext(side * Int(rasterScale)) else { return nil }
        context.scaleBy(x: rasterScale, y: rasterScale)

        let colorSpace = context.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let white = CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!
        let markerGray = CGColor(colorSpace: colorSpace, components: [153.0 / 255.0, 153.0 / 255.0, 153.0 / 255.0, 1])!
        let black = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])!
        context.setFillColor(black)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)

        for marker in 0..<12 {
            let isCardinal = marker.isMultiple(of: 3)
            drawRadialLine(
                in: context,
                index: marker,
                innerRadius: isCardinal ? cardinalMarkerInnerRadius : secondaryMarkerInnerRadius,
                width: isCardinal ? 1.8 : 1.3,
                color: isCardinal ? white : markerGray
            )
        }

        let normalizedHour = ((hour % 12) + 12) % 12
        let normalizedMinute = ((minute % 60) + 60) % 60
        let hourAngle = (Double(normalizedHour) + Double(normalizedMinute) / 60) * .pi / 6
        let minuteAngle = Double(normalizedMinute) * .pi / 30
        drawHand(in: context, angle: hourAngle, length: 14, width: 3.4, color: white)
        drawHand(in: context, angle: minuteAngle, length: 19.5, width: 2.2, color: white)

        context.setFillColor(white)
        context.fillEllipse(in: CGRect(x: center.x - 1.9, y: center.y - 1.9, width: 3.8, height: 3.8))

        guard let rendered = context.makeImage(), let output = makeContext(side) else { return nil }
        output.interpolationQuality = .high
        output.setBlendMode(.copy)
        output.draw(rendered, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = output.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image)
    }

    private static func makeContext(_ size: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func drawRadialLine(
        in context: CGContext,
        index: Int,
        innerRadius: CGFloat,
        width: CGFloat,
        color: CGColor
    ) {
        let angle = Double(index) * .pi / 6
        let direction = CGPoint(x: CGFloat(sin(angle)), y: CGFloat(cos(angle)))
        let start = CGPoint(
            x: center.x + direction.x * innerRadius,
            y: center.y + direction.y * innerRadius
        )
        let end = CGPoint(
            x: center.x + direction.x * outerMarkerRadius,
            y: center.y + direction.y * outerMarkerRadius
        )
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.beginPath()
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
    }

    private static func drawHand(
        in context: CGContext,
        angle: Double,
        length: CGFloat,
        width: CGFloat,
        color: CGColor
    ) {
        let end = CGPoint(
            x: center.x + CGFloat(sin(angle)) * length,
            y: center.y + CGFloat(cos(angle)) * length
        )
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.beginPath()
        context.move(to: center)
        context.addLine(to: end)
        context.strokePath()
    }
}

@MainActor
final class AnalogClockMinuteTicker {
    private(set) var isEnabled = false
    private var task: Task<Void, Never>?
    var onMinute: (() -> Void)?

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        task?.cancel()
        task = nil
        guard enabled else { return }
        onMinute?()
        scheduleNextMinute()
    }

    func refreshImmediately() {
        guard isEnabled else { return }
        task?.cancel()
        task = nil
        onMinute?()
        scheduleNextMinute()
    }

    static func intervalUntilNextMinuteBoundary(after date: Date, calendar: Calendar = .current) -> TimeInterval {
        guard let interval = calendar.dateInterval(of: .minute, for: date) else { return 60 }
        let remaining = interval.end.timeIntervalSince(date)
        return remaining > 0 ? remaining : 60
    }

    private func scheduleNextMinute() {
        guard isEnabled else { return }
        let delay = Self.intervalUntilNextMinuteBoundary(after: Date())
        let nanoseconds = UInt64(max(0.001, delay) * 1_000_000_000)
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard let self, self.isEnabled else { return }
            self.task = nil
            self.onMinute?()
            self.scheduleNextMinute()
        }
    }
}
