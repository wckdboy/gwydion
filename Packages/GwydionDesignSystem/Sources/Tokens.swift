import GwydionCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Editorial-instrument palette (GWYDION.md §5). Hex values live in `GwydionPaletteHex` (GwydionCore)
/// so contrast is unit-tested without UI frameworks. Error/warning use semantic system colours.
public enum GwydionColor {
    public static let canvas = dynamic(light: GwydionPaletteHex.lightCanvas, dark: GwydionPaletteHex.darkCanvas)
    public static let raised = dynamic(light: GwydionPaletteHex.lightRaised, dark: GwydionPaletteHex.darkRaised)
    public static let ink = dynamic(light: GwydionPaletteHex.lightInk, dark: GwydionPaletteHex.darkInk)
    public static let muted = dynamic(light: GwydionPaletteHex.lightMuted, dark: GwydionPaletteHex.darkMuted)
    public static let line = dynamic(light: GwydionPaletteHex.lightLine, dark: GwydionPaletteHex.darkLine)
    public static let accent = dynamic(light: GwydionPaletteHex.lightAccent, dark: GwydionPaletteHex.darkAccent)
    public static let critical = Color.red
    public static let caution = Color.orange

    static func dynamic(light: String, dark: String) -> Color {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
        #elseif canImport(AppKit)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
        #endif
    }
}

private func rgb(_ hex: String) -> (CGFloat, CGFloat, CGFloat) {
    let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let value = UInt32(cleaned, radix: 16) ?? 0
    return (
        CGFloat((value >> 16) & 0xFF) / 255,
        CGFloat((value >> 8) & 0xFF) / 255,
        CGFloat(value & 0xFF) / 255
    )
}

#if canImport(UIKit)
extension UIColor {
    convenience init(hex: String) {
        let (r, g, b) = rgb(hex)
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
#elseif canImport(AppKit)
extension NSColor {
    convenience init(hex: String) {
        let (r, g, b) = rgb(hex)
        self.init(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}
#endif

/// 4pt spacing scale (GWYDION.md §5).
public enum GwydionSpacing {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let s: CGFloat = 12
    public static let m: CGFloat = 16
    public static let l: CGFloat = 20
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
    /// Minimum interactive target.
    public static let touchTarget: CGFloat = 44
    /// Readable reader column on regular-width layouts.
    public static let readableWidth: CGFloat = 680
}

public enum GwydionTypography {
    /// Editorial treatment for the wordmark: tracked uppercase.
    public static func wordmark(_ text: String) -> some View {
        Text(verbatim: text.uppercased())
            .font(.footnote.weight(.semibold))
            .tracking(2.4)
            .foregroundStyle(GwydionColor.muted)
    }

    /// Article body font: system serif (New York) when preferred, otherwise SF Pro. Scales with Dynamic Type.
    public static func body(serif: Bool) -> Font {
        serif ? .system(.body, design: .serif) : .body
    }

    public static func headline(serif: Bool) -> Font {
        serif ? .system(.title2, design: .serif).weight(.semibold) : .title2.weight(.semibold)
    }
}
