import SwiftUI

/// Direction A, "Instrument": Lucent's semantic colour tokens.
///
/// Every colour has exactly one meaning:
/// - `focus` (cyan): alignment signals only: the focus square, focus peaking, the level guide.
/// - `warning` (amber): heat, storage, clipping and changed settings, always with a word or ⚠.
/// - `record` (red): recording only, always with REC/time and the frame around the image.
/// Everything else is neutral, so the picture is judged without a tint around it.
/// Selection is shown with a light plate, never with colour.
enum Tokens {
    static let surround: UInt32 = 0x1C1D1F
    static let deck: UInt32 = 0x26282B
    static let separator: UInt32 = 0x3B3E42
    static let textPrimary: UInt32 = 0xF1F1EC
    static let textSecondary: UInt32 = 0xA9ADB1
    static let textDisabled: UInt32 = 0x74787D
    static let onPlate: UInt32 = 0x18191B
    static let focus: UInt32 = 0x4FD3EA
    static let warning: UInt32 = 0xF4B544
    static let record: UInt32 = 0xFF4D3D

    /// sRGB components 0...1.
    static func rgb(_ hex: UInt32) -> (red: Double, green: Double, blue: Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    /// WCAG contrast ratio between two colours (1...21).
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            let c = rgb(hex)
            func channel(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
        }
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

extension Color {
    init(hex: UInt32) {
        let c = Tokens.rgb(hex)
        self.init(red: c.red, green: c.green, blue: c.blue)
    }
}

enum Palette {
    static let surround = Color(hex: Tokens.surround)
    static let deck = Color(hex: Tokens.deck)
    static let separator = Color(hex: Tokens.separator)
    static let textPrimary = Color(hex: Tokens.textPrimary)
    static let textSecondary = Color(hex: Tokens.textSecondary)
    static let textDisabled = Color(hex: Tokens.textDisabled)
    /// The control being adjusted sits on a light plate with dark text.
    static let plate = Color(hex: Tokens.textPrimary)
    static let onPlate = Color(hex: Tokens.onPlate)
    static let focus = Color(hex: Tokens.focus)
    static let warning = Color(hex: Tokens.warning)
    static let record = Color(hex: Tokens.record)
    /// Behind anything drawn over the live image.
    static let scrim = Color(hex: Tokens.surround).opacity(0.55)

    // Earlier names, kept so every screen and sheet picks up the new colours.
    static let matte = surround
    static let ink = textPrimary
    static let quiet = textSecondary
    static let rule = separator
}

/// Type: the system font (SF Pro) with tabular figures, so values don't jitter as they change.
/// Monospace is used only for the recording timecode.
enum LucentFont {
    static let label = Font.system(.caption2, weight: .semibold)
    static let value = Font.system(.footnote, weight: .semibold).monospacedDigit()
    static let status = Font.system(.footnote, weight: .medium).monospacedDigit()
    static let control = Font.system(.caption, weight: .semibold)
    static let lens = Font.system(.subheadline, weight: .semibold).monospacedDigit()
    static let timecode = Font.system(.footnote, design: .monospaced, weight: .semibold)
}

enum LucentSize {
    static let corner: CGFloat = 10
    static let target: CGFloat = 44
}
