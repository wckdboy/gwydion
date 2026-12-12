import GwydionCore
import SwiftUI

// App chrome (issue #31): the brand mark, the sidebar header and the edition strip shown in the tab bar's bottom
// accessory (iPhone) and the sidebar (iPad). The strip is content inside system Liquid Glass (the accessory
// container), so it draws no glass of its own; in the sidebar it sits on a frosted card instead, because glass
// on glass is not used.

/// The Gwydion mark as a vector glyph: four crescents sweeping out from an open centre, echoing the frosted
/// silver swirl of the app icon (no bitmap asset is needed, so it is sharp at every size).
public struct GwydionMarkShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        func point(_ distance: CGFloat, _ degrees: CGFloat, _ rotation: CGFloat) -> CGPoint {
            let angle = (degrees + rotation - 90) * .pi / 180
            return CGPoint(x: centre.x + radius * distance * cos(angle), y: centre.y + radius * distance * sin(angle))
        }
        var path = Path()
        for blade in 0..<4 {
            let rotation = CGFloat(blade) * 90
            path.move(to: point(0.14, 0, rotation))
            path.addCurve(to: point(0.98, 128, rotation), control1: point(0.66, -12, rotation), control2: point(1.10, 62, rotation))
            path.addCurve(to: point(0.14, 0, rotation), control1: point(0.76, 74, rotation), control2: point(0.38, 24, rotation))
            path.closeSubpath()
        }
        return path
    }
}

/// The app icon in miniature: the silver mark on a top-lit graphite tile. It keeps the icon's dark graphite in
/// both appearances (it is the icon, not a surface). Decorative: hidden from VoiceOver.
public struct GwydionMarkTile: View {
    @ScaledMetric private var size: CGFloat

    public init(size: CGFloat = 32) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .title3)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [GwydionColor.iconGraphiteTop, GwydionColor.iconGraphite], startPoint: .top, endPoint: .bottom))
            GwydionMarkShape()
                .fill(LinearGradient(colors: [GwydionColor.iconSilverLit, GwydionColor.iconSilver], startPoint: .top, endPoint: .bottom))
                .padding(size * 0.17)
            shape.strokeBorder(GwydionColor.iconEdge, lineWidth: max(0.5, size / 64))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Mark and name for the iPad sidebar header. Read by VoiceOver as one heading, "Gwydion".
public struct GwydionBrandHeader: View {
    public init() {}

    public var body: some View {
        HStack(spacing: GwydionSpacing.s) {
            GwydionMarkTile(size: 34)
            Text(verbatim: "Gwydion")
                .font(.title2.weight(.semibold))
                .foregroundStyle(GwydionColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, GwydionSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A thin progress line for the frozen edition. Always paired with a text count (no colour-only state);
/// animates only when Reduce Motion is off.
public struct EditionProgressLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let fraction: Double

    public init(handled: Int, total: Int) {
        fraction = total > 0 ? min(1, max(0, Double(handled) / Double(total))) : 0
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(GwydionColor.line)
                Capsule()
                    .fill(GwydionColor.accent)
                    .frame(width: max(fraction > 0 ? 3 : 0, proxy.size.width * fraction))
            }
        }
        .frame(height: 3)
        .animation(reduceMotion ? nil : .snappy, value: fraction)
        .accessibilityHidden(true)
    }
}

/// Layout of the edition strip: an icon, the title and count with a thin progress line, and a trailing action
/// label. Callers wrap it in one `Button`, so the whole strip is a single target with one VoiceOver label.
/// It takes the first layout that fits: one row with "Continue ›" (the iPhone accessory), or the title stacked
/// over the count with a chevron (the narrower iPad sidebar). `compact` (the tab bar's inline accessory) keeps
/// only the icon, the count and a chevron.
public struct EditionStripLabel: View {
    private let title: Text
    private let detail: Text?
    private let progress: (handled: Int, total: Int)?
    private let actionTitle: Text
    private let systemImage: String
    private let compact: Bool
    private let capsTextSize: Bool

    /// `capsTextSize`: true in a fixed-height bar (the tab bar accessory); false where the strip can grow
    /// (the iPad sidebar), so text keeps scaling at accessibility sizes.
    public init(
        title: Text,
        detail: Text? = nil,
        progress: (handled: Int, total: Int)? = nil,
        actionTitle: Text,
        systemImage: String,
        compact: Bool = false,
        capsTextSize: Bool = true
    ) {
        self.title = title
        self.detail = detail
        self.progress = progress
        self.actionTitle = actionTitle
        self.systemImage = systemImage
        self.compact = compact
        self.capsTextSize = capsTextSize
    }

    public var body: some View {
        Group {
            if compact {
                HStack(spacing: GwydionSpacing.s) {
                    icon
                    (detail ?? title)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(GwydionColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    chevron
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    wide
                    stacked
                }
            }
        }
        .padding(.horizontal, GwydionSpacing.m)
        .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
        .contentShape(Rectangle())
        // Bars keep a fixed height: text stops growing at the largest non-accessibility size, and the Large
        // Content Viewer (long press) shows the strip enlarged at accessibility sizes instead.
        .dynamicTypeSize(capsTextSize ? ...DynamicTypeSize.xxxLarge : ...DynamicTypeSize.accessibility5)
        .accessibilityShowsLargeContentViewer {
            Label { detail ?? title } icon: { Image(systemName: systemImage) }
        }
    }

    /// Icon · title and count, progress line beneath · Continue ›
    private var wide: some View {
        HStack(spacing: GwydionSpacing.s) {
            icon
            VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: GwydionSpacing.xs) {
                    titleText
                    if let detail { detailText(detail) }
                }
                if let progress {
                    EditionProgressLine(handled: progress.handled, total: progress.total)
                        .frame(maxWidth: 220)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: GwydionSpacing.xs)
            HStack(spacing: GwydionSpacing.xxs) {
                actionTitle
                Image(systemName: "chevron.forward")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(GwydionColor.accent)
            .lineLimit(1)
            .fixedSize()
        }
    }

    /// Icon · title over count and progress line · ›
    private var stacked: some View {
        HStack(spacing: GwydionSpacing.s) {
            icon
            VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                titleText
                if detail != nil || progress != nil {
                    HStack(spacing: GwydionSpacing.xs) {
                        if let detail { detailText(detail) }
                        if let progress {
                            EditionProgressLine(handled: progress.handled, total: progress.total)
                                .frame(minWidth: 40, maxWidth: 160)
                        }
                    }
                }
            }
            Spacer(minLength: GwydionSpacing.xs)
            chevron
        }
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.medium))
            .foregroundStyle(GwydionColor.accent)
            .accessibilityHidden(true)
    }

    private var chevron: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(GwydionColor.accent)
    }

    private var titleText: some View {
        title
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(GwydionColor.ink)
            .lineLimit(1)
    }

    private func detailText(_ detail: Text) -> some View {
        detail
            .font(.footnote.monospacedDigit())
            .foregroundStyle(GwydionColor.muted)
            .lineLimit(1)
            .fixedSize()
    }
}

extension View {
    /// Content scrolls softly under the glass navigation bar and bottom bars (Liquid Glass scroll edge effect).
    public func glassScrollEdges() -> some View {
        scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }
}

extension GwydionColor {
    // The app icon's own colours (GWYDION.md §5: frosted silver mark on top-lit graphite): the dark palette's
    // backdrop top and canvas for the tile, its ink and a deeper silver for the mark. Fixed in both appearances,
    // like the icon on the Home Screen.
    static let iconGraphiteTop = dynamic(light: GwydionPaletteHex.darkCanvasTop, dark: GwydionPaletteHex.darkCanvasTop)
    static let iconGraphite = dynamic(light: GwydionPaletteHex.darkCanvas, dark: GwydionPaletteHex.darkCanvas)
    static let iconSilverLit = dynamic(light: GwydionPaletteHex.darkInk, dark: GwydionPaletteHex.darkInk)
    static let iconSilver = dynamic(light: "#8A96A6", dark: "#8A96A6")
    static let iconEdge = dynamic(light: "#FFFFFF", dark: "#FFFFFF", lightAlpha: 0.18, darkAlpha: 0.16)
}
