import CoreImage
import SwiftUI

/// The false-colour bands, in percent of full brightness (roughly IRE for video).
/// Anything outside a band is shown as grey at its own brightness.
enum FalseColorScale {

    struct Band: Identifiable, Sendable {
        let from: Double
        let to: Double
        let red: Double, green: Double, blue: Double
        let meaning: String
        var id: Double { from }
        var color: Color { Color(red: red, green: green, blue: blue) }
        var range: String { "\(Int(from))–\(Int(to))%" }
    }

    /// Darkest first. Mid-grey (green) and skin (pink) are where most people place exposure.
    static let bands: [Band] = [
        Band(from: 0, to: 2, red: 0.5, green: 0.15, blue: 0.7, meaning: "Crushed black"),
        Band(from: 2, to: 10, red: 0.15, green: 0.35, blue: 0.95, meaning: "Deep shadow"),
        Band(from: 38, to: 46, red: 0.2, green: 0.8, blue: 0.3, meaning: "Mid-grey"),
        Band(from: 52, to: 60, red: 0.95, green: 0.5, blue: 0.7, meaning: "Light skin"),
        Band(from: 92, to: 98, red: 1.0, green: 0.85, blue: 0.1, meaning: "Near clipping"),
        Band(from: 98, to: 100, red: 1.0, green: 0.15, blue: 0.1, meaning: "Clipped"),
    ]

    /// Colour for a brightness from 0 to 1.
    static func color(for brightness: Double) -> (Double, Double, Double) {
        let percent = brightness * 100
        if let band = bands.first(where: { percent >= $0.from && (percent < $0.to || ($0.to == 100 && percent <= 100)) }) {
            return (band.red, band.green, band.blue)
        }
        return (brightness, brightness, brightness)
    }

    /// 256 × 1 lookup strip for Core Image's CIColorMap.
    static func rampImage() -> CIImage {
        var bytes = [UInt8](repeating: 255, count: 256 * 4)
        for index in 0..<256 {
            let (r, g, b) = color(for: Double(index) / 255)
            bytes[index * 4] = UInt8((r * 255).rounded())
            bytes[index * 4 + 1] = UInt8((g * 255).rounded())
            bytes[index * 4 + 2] = UInt8((b * 255).rounded())
        }
        return CIImage(bitmapData: Data(bytes), bytesPerRow: 256 * 4,
                       size: CGSize(width: 256, height: 1), format: .RGBA8, colorSpace: nil)
    }
}

/// Key for the false-colour bands, shown along the bottom of the viewfinder while it is on.
struct FalseColorLegend: View {
    var body: some View {
        HStack(spacing: 6) {
            ForEach(FalseColorScale.bands) { band in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(band.color).frame(width: 10, height: 10)
                    Text(band.range)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .accessibilityElement()
                .accessibilityLabel("\(band.meaning), \(Int(band.from)) to \(Int(band.to)) percent")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Palette.matte.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
        .allowsHitTesting(false)
    }
}
