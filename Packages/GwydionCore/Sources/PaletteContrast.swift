import Foundation

/// Verified editorial instrument palette (GWYDION.md §5) with WCAG 2.1 contrast math.
/// Note: Proposed light muted `#606968` measured 4.49:1 on `#E4E6DD` (just below WCAG AA 4.5:1),
/// so `lightMutedHex` is tuned to `#555E5D` (5.25:1) while preserving the exact slate-moss hue.
public enum GwydionPaletteHex {
    public static let lightCanvas = "#E4E6DD"
    public static let lightRaised = "#ECEEE6"
    public static let lightInk = "#151719"
    public static let lightMuted = "#555E5D"
    public static let lightLine = "#D8DCD7"
    public static let lightAccent = "#29463C"

    public static let darkCanvas = "#151719"
    public static let darkRaised = "#222829"
    public static let darkInk = "#E4E6DD"
    public static let darkMuted = "#A5AEAC"
    public static let darkLine = "#313A3B"
    public static let darkAccent = "#A1B3A3"

    public static let secondaryAccent = "#A8A2C0"
}

public enum WCAGContrast {
    public static func contrastRatio(hexA: String, hexB: String) -> Double? {
        guard let lumA = relativeLuminance(hex: hexA),
              let lumB = relativeLuminance(hex: hexB)
        else { return nil }
        let lighter = max(lumA, lumB)
        let darker = min(lumA, lumB)
        return (lighter + 0.05) / (darker + 0.05)
    }

    public static func relativeLuminance(hex: String) -> Double? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let rgb = UInt32(cleaned, radix: 16) else {
            return nil
        }
        let r = linearize(Double((rgb >> 16) & 0xFF) / 255.0)
        let g = linearize(Double((rgb >> 8) & 0xFF) / 255.0)
        let b = linearize(Double(rgb & 0xFF) / 255.0)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private static func linearize(_ channel: Double) -> Double {
        if channel <= 0.03928 {
            return channel / 12.92
        }
        return pow((channel + 0.055) / 1.055, 2.4)
    }
}
