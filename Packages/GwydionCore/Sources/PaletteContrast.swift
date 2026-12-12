import Foundation

/// Graphite and glass palette (owner direction 2026-12-12, matching the app icon: a frosted silver mark on
/// graphite). Dark is the default appearance. Every text pair is unit-tested for WCAG 2.1 AA (4.5:1) against the
/// canvas, the lighter top of the backdrop gradient, and raised (glass fallback) surfaces.
public enum GwydionPaletteHex {
    public static let lightCanvas = "#E6E9ED"
    /// Top of the light backdrop gradient.
    public static let lightCanvasTop = "#F3F5F7"
    public static let lightRaised = "#F4F6F8"
    public static let lightInk = "#111317"
    public static let lightMuted = "#4D5562"
    public static let lightLine = "#D2D7DE"
    /// Slate glass.
    public static let lightAccent = "#33455B"

    public static let darkCanvas = "#101216"
    /// Top of the dark backdrop gradient (the icon's graphite).
    public static let darkCanvasTop = "#25282E"
    public static let darkRaised = "#1C1F25"
    public static let darkInk = "#E9EDF2"
    public static let darkMuted = "#9AA3AF"
    public static let darkLine = "#2E333B"
    /// Frosted silver, the colour of the icon's glass mark.
    public static let darkAccent = "#B4C2D4"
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
