import AppKit
import CoreGraphics
import Foundation

struct CalendarDialArtworkRenderer {
    private static let side: CGFloat = 64
    private static let weekdaySide: CGFloat = 5.2
    private static let weekdayGap: CGFloat = 3.4
    private static let weekdayTop: CGFloat = 58.2

    static func makeBitmap(at date: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> NSBitmapImageRep? {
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
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)

        let parts = dateParts(for: date, calendar: calendar, locale: locale)
        let deviceColorSpace = CGColorSpaceCreateDeviceRGB()
        let markerGray = CGColor(
            colorSpace: deviceColorSpace,
            components: [68.0 / 255.0, 68.0 / 255.0, 68.0 / 255.0, 1]
        )!
        let white = CGColor(colorSpace: deviceColorSpace, components: [1, 1, 1, 1])!
        let rowWidth = weekdaySide * 7 + weekdayGap * 6
        let rowLeft = (side - rowWidth) / 2
        for index in 0..<7 {
            let rect = CGRect(
                x: rowLeft + CGFloat(index) * (weekdaySide + weekdayGap),
                y: weekdayTop - weekdaySide,
                width: weekdaySide,
                height: weekdaySide
            )
            let path = CGPath(
                roundedRect: rect,
                cornerWidth: 1.45,
                cornerHeight: 1.45,
                transform: nil
            )
            context.addPath(path)
            context.setFillColor(index == parts.mondayFirstWeekdayIndex ? white : markerGray)
            context.fillPath()
        }

        drawCentered(
            parts.dayNumber,
            size: 31,
            weight: .bold,
            color: .white,
            baseline: 17,
            in: context
        )
        drawCentered(
            parts.caption,
            size: 6.4,
            weight: .medium,
            color: .white,
            baseline: 5.6,
            in: context
        )
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    static func dateParts(for date: Date, calendar: Calendar = .current, locale: Locale = .current) -> CalendarDialDateParts {
        let components = calendar.dateComponents([.day, .weekday, .month], from: date)
        let weekday = min(7, max(1, components.weekday ?? 1))
        let month = min(12, max(1, components.month ?? 1))
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        let weekdaySymbols = formatter.shortWeekdaySymbols ?? []
        let monthSymbols = formatter.shortMonthSymbols ?? []
        let weekdayName = weekdaySymbols.indices.contains(weekday - 1) ? weekdaySymbols[weekday - 1] : "Sun"
        let monthName = monthSymbols.indices.contains(month - 1) ? monthSymbols[month - 1] : "Jan"
        return CalendarDialDateParts(
            dayNumber: String(components.day ?? 1),
            mondayFirstWeekdayIndex: (weekday + 5) % 7,
            caption: "\(weekdayName.lowercased()) · \(monthName.lowercased())"
        )
    }

    private static func drawCentered(
        _ text: String,
        size: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        baseline: CGFloat,
        in context: CGContext
    ) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let rendered = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .kern: size < 8 ? 0.1 : 0,
        ])
        rendered.draw(at: CGPoint(x: (side - rendered.size().width) / 2, y: baseline))
    }
}

struct CalendarDialDateParts: Equatable {
    let dayNumber: String
    let mondayFirstWeekdayIndex: Int
    let caption: String
}

@MainActor
final class CalendarDialMidnightTicker {
    private(set) var isEnabled = false
    private var task: Task<Void, Never>?
    var onDateChanged: (() -> Void)?

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        task?.cancel()
        task = nil
        guard enabled else { return }
        onDateChanged?()
        scheduleNextMidnight()
    }

    func refreshImmediately() {
        guard isEnabled else { return }
        task?.cancel()
        task = nil
        onDateChanged?()
        scheduleNextMidnight()
    }

    static func intervalUntilNextMidnight(after date: Date, calendar: Calendar = .current) -> TimeInterval {
        let startOfToday = calendar.startOfDay(for: date)
        guard let nextMidnight = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return 86_400 }
        let remaining = nextMidnight.timeIntervalSince(date)
        return remaining > 0 ? remaining : 86_400
    }

    private func scheduleNextMidnight() {
        guard isEnabled else { return }
        let delay = Self.intervalUntilNextMidnight(after: Date(), calendar: .current)
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(max(0.001, delay) * 1_000_000_000))
            } catch {
                return
            }
            guard let self, self.isEnabled else { return }
            self.task = nil
            self.onDateChanged?()
            self.scheduleNextMidnight()
        }
    }
}
