import AppKit
import Foundation

/// Converts canonical, preview-oriented bitmaps into the raster expected by
/// the N3 LCD. Renderers and software previews never apply this correction.
enum LCDArtworkPipeline {
    private static let side = 64

    static func previewImage(from canonicalArtwork: NSBitmapImageRep) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(canonicalArtwork)
        return image
    }

    static func makeDeviceJPEG(from canonicalArtwork: NSBitmapImageRep) -> Data? {
        guard let hardwareCorrected = rotateForN3(canonicalArtwork) else { return nil }
        return hardwareCorrected.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    }

    private static func rotateForN3(_ source: NSBitmapImageRep) -> NSBitmapImageRep? {
        guard let image = source.cgImage,
              let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        // The panel rotates incoming artwork counterclockwise, so rotate the
        // canonical raster clockwise once before JPEG encoding.
        context.translateBy(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
        context.rotate(by: -.pi / 2)
        context.translateBy(x: -CGFloat(side) / 2, y: -CGFloat(side) / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let corrected = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: corrected)
    }
}
