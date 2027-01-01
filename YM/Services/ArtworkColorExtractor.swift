import SwiftUI
import UIKit

/// Extracts a lush Apple Music-style 4-color palette from album artwork
/// to drive the animated iOS 18 `MeshGradient` background.
enum ArtworkColorExtractor {
    static let defaultPalette: [Color] = [
        Color(red: 0.42, green: 0.11, blue: 0.25),
        Color(red: 0.18, green: 0.09, blue: 0.30),
        Color(red: 0.09, green: 0.12, blue: 0.24),
        Color(red: 0.28, green: 0.07, blue: 0.16)
    ]

    static func extractPalette(from image: UIImage) -> [Color] {
        guard let cg = image.cgImage else { return defaultPalette }
        let width = 24
        let height = 24
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return defaultPalette }

        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Sample 4 quadrants for natural spatial color harmony
        let quadrants = [
            (0..<12, 0..<12),
            (12..<24, 0..<12),
            (0..<12, 12..<24),
            (12..<24, 12..<24)
        ]

        return quadrants.map { xs, ys in
            var rSum: Double = 0, gSum: Double = 0, bSum: Double = 0, count: Double = 0
            for y in ys {
                for x in xs {
                    let idx = (y * width + x) * 4
                    let r = Double(raw[idx]) / 255.0
                    let g = Double(raw[idx + 1]) / 255.0
                    let b = Double(raw[idx + 2]) / 255.0
                    rSum += r; gSum += g; bSum += b; count += 1
                }
            }
            guard count > 0 else { return defaultPalette[0] }
            let uiColor = UIColor(
                red: rSum / count,
                green: gSum / count,
                blue: bSum / count,
                alpha: 1.0
            )
            // Keep rich vibrancy while ensuring crisp white lyric legibility
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            uiColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let tunedSat = min(max(s * 1.25, 0.32), 0.88)
            let tunedBri = min(max(b * 0.72, 0.20), 0.56)
            return Color(hue: Double(h), saturation: Double(tunedSat), brightness: Double(tunedBri))
        }
    }
}
