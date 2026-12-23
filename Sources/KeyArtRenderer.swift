import AppKit
import Foundation

enum KeyArtRenderer {
    static func makeBlankBitmap() -> NSBitmapImageRep? {
        let side = 64
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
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
        graphics.cgContext.setFillColor(NSColor.black.cgColor)
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    static func makeBitmap(title: String, iconURL: URL?) -> NSBitmapImageRep? {
        let side = 64
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high

        let context = graphics.cgContext
        context.setFillColor(NSColor(calibratedRed: 0.10, green: 0.15, blue: 0.22, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))

        // The N3 family expects configured source artwork rotated by 90 degrees.
        context.saveGState()
        context.translateBy(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
        context.rotate(by: .pi / 2)
        context.translateBy(x: -CGFloat(side) / 2, y: -CGFloat(side) / 2)

        if let iconURL, let image = NSImage(contentsOf: iconURL) {
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = value.isEmpty ? "•" : String(value.prefix(8))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: display.count > 5 ? 11 : 14, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let text = NSAttributedString(string: display, attributes: attributes)
            let textSize = text.size()
            text.draw(at: CGPoint(x: (CGFloat(side) - textSize.width) / 2, y: (CGFloat(side) - textSize.height) / 2))
        }

        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }
}
