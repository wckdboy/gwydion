import SwiftUI

// Graphite and glass (GWYDION.md §5). The app icon is a frosted silver mark on top-lit graphite. Screens follow
// it in two layers:
// - Controls and navigation use the system's Liquid Glass: tab bar, toolbars, `.glass` and `.glassProminent`
//   buttons and the segmented picker. The OS handles Reduce Transparency, Increase Contrast and motion for them.
// - Content (rows, cards, the reader) sits on frosted graphite surfaces: translucent fills with a lit upper edge.
//   They are drawn here, not with `glassEffect`, because Liquid Glass belongs to the control layer and long lists
//   of live glass would cost scrolling performance. With Reduce Transparency they fall back to an opaque
//   `raised` fill.

/// Backdrop behind every screen: the icon's top-lit graphite gradient with a faint silver glow at the top.
public struct GwydionBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        ZStack {
            LinearGradient(colors: [GwydionColor.canvasTop, GwydionColor.canvas], startPoint: .top, endPoint: .bottom)
            RadialGradient(
                colors: [GwydionColor.accent.opacity(colorScheme == .dark ? 0.12 : 0.10), .clear],
                center: UnitPoint(x: 0.5, y: -0.08),
                startRadius: 0,
                endRadius: 560
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Background for a list row: frosted graphite, or the accent fill when the row is the split view's selection.
public struct GlassRowBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let isSelected: Bool

    public init(isSelected: Bool = false) {
        self.isSelected = isSelected
    }

    public var body: some View {
        if isSelected {
            GwydionColor.accent
        } else if reduceTransparency {
            GwydionColor.raised
        } else {
            LinearGradient(colors: [GwydionColor.glassSheen, GwydionColor.glassFill], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// A frosted card with a lit edge, for standalone content blocks (edition header, completion, onboarding).
private struct GlassCard: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let padding: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if reduceTransparency {
                    shape.fill(GwydionColor.raised)
                } else {
                    shape.fill(LinearGradient(
                        colors: [GwydionColor.glassSheen, GwydionColor.glassFill],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                }
            }
            .overlay {
                shape.strokeBorder(
                    reduceTransparency
                        ? AnyShapeStyle(GwydionColor.line)
                        : AnyShapeStyle(LinearGradient(
                            colors: [GwydionColor.glassEdgeLit, GwydionColor.glassEdgeShade],
                            startPoint: .top,
                            endPoint: .bottom
                        )),
                    lineWidth: 1
                )
            }
    }
}

extension View {
    /// Puts the graphite backdrop behind a screen and hides the default list/form background.
    public func gwydionBackdrop() -> some View {
        scrollContentBackground(.hidden)
            .background { GwydionBackdrop() }
    }

    /// Frosted rows for every row in a list section.
    public func glassRows() -> some View {
        listRowBackground(GlassRowBackground())
    }

    /// Wraps content in a frosted card with a lit edge.
    public func glassCard(padding: CGFloat = GwydionSpacing.m) -> some View {
        modifier(GlassCard(padding: padding))
    }

    /// Primary action: a prominent Liquid Glass button tinted with the silver accent, with dark label text so it
    /// keeps contrast (canvas on accent, tested in the palette suite).
    public func gwydionPrimaryButton() -> some View {
        buttonStyle(.glassProminent)
            .tint(GwydionColor.accent)
            .foregroundStyle(GwydionColor.canvas)
    }

    /// Secondary action: a clear Liquid Glass button.
    public func gwydionSecondaryButton() -> some View {
        buttonStyle(.glass)
            .foregroundStyle(GwydionColor.ink)
    }
}

extension View {
    /// Spacing between list rows so each row reads as its own frosted card (iOS; macOS lists keep defaults).
    @ViewBuilder
    public func cardRowSpacing() -> some View {
        #if os(iOS)
        listRowSpacing(GwydionSpacing.s)
        #else
        self
        #endif
    }
}
