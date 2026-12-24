import AppKit
import Foundation

enum LCDArtworkSourceKind: Equatable {
    case configured
    case agentRadar
    case liveTile
    case systemVolumeFeedback
}

/// Owns the source-specific N3 JPEG preparation. Configured artwork keeps its
/// existing adapter correction. Agent Radar's bitmap matches the preview, but
/// the physical LCD renders it 90 degrees counterclockwise, so compensate in
/// this dynamic path before JPEG encoding.
enum LCDArtworkPipeline {
    private static let side = 64

    static func makeDeviceJPEG(from source: NSBitmapImageRep, sourceKind: LCDArtworkSourceKind) -> Data? {
        let output: NSBitmapImageRep
        switch sourceKind {
        case .configured:
            guard let adapterCorrected = applyN3AdapterCorrection(to: source) else { return nil }
            output = adapterCorrected
        case .agentRadar, .liveTile, .systemVolumeFeedback:
            guard let lcdCorrected = rotate(source, by: -.pi / 2) else { return nil }
            output = lcdCorrected
        }
        return output.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    }

    private static func applyN3AdapterCorrection(to source: NSBitmapImageRep) -> NSBitmapImageRep? {
        rotate(source, by: .pi)
    }

    private static func rotate(_ source: NSBitmapImageRep, by angle: CGFloat) -> NSBitmapImageRep? {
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

        context.translateBy(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
        context.rotate(by: angle)
        context.translateBy(x: -CGFloat(side) / 2, y: -CGFloat(side) / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let corrected = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: corrected)
    }
}
