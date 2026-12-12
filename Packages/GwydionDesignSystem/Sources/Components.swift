import SwiftUI

// Localization pattern (every package with user-facing text): literals resolve from the
// `Localizable.xcstrings` of the package that declares them, never from the app's main bundle.
// - A view:            `Text("…", bundle: .module)`
// - A SwiftUI title:   `LocalizedStringResource("…", bundle: .module)`
// - A plain `String`:  `String(localized: "…", bundle: .module)`
// Data (feed titles, authors, URLs, notes, error text from lower layers, which those Foundation-only
// packages localize themselves with `String(localized:bundle: .module)`) stays verbatim:
// `Text(verbatim:)`. The components below take `Text`, so every caller chooses explicitly.

/// A status label that never relies on colour alone: always icon + text.
public struct StatusLabel: View {
    public enum Tone: Sendable { case neutral, positive, caution, critical }

    private let title: Text
    private let systemImage: String
    private let tone: Tone

    public init(_ title: Text, systemImage: String, tone: Tone = .neutral) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        Label { title } icon: { Image(systemName: systemImage) }
            .font(.footnote)
            .foregroundStyle(color)
            .labelStyle(.titleAndIcon)
    }

    @Environment(\.gwydionOnAccent) private var onAccent

    private var color: Color {
        if onAccent { return GwydionColor.canvas }
        switch tone {
        case .neutral: return GwydionColor.muted
        case .positive: return GwydionColor.accent
        case .caution: return GwydionColor.caution
        case .critical: return GwydionColor.critical
        }
    }
}

/// Monogram glyph derived from a source title (no remote favicons are fetched).
public struct SourceGlyph: View {
    @Environment(\.gwydionOnAccent) private var onAccent
    private let title: String
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 22

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        Text(verbatim: monogram)
            .font(.caption2.weight(.bold))
            .foregroundStyle(onAccent ? GwydionColor.accent : GwydionColor.canvas)
            .frame(width: size, height: size)
            .background(onAccent ? GwydionColor.canvas : GwydionColor.accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }

    private var monogram: String {
        let letters = title.split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? "•" : String(letters).uppercased()
    }
}

/// Compact progress readout for a frozen edition ("3 of 12").
public struct EditionProgress: View {
    private let handled: Int
    private let total: Int

    public init(handled: Int, total: Int) {
        self.handled = handled
        self.total = total
    }

    public var body: some View {
        HStack(spacing: GwydionSpacing.xs) {
            ProgressView(value: Double(handled), total: Double(max(total, 1)))
                .tint(GwydionColor.accent)
                .frame(maxWidth: 120)
                .accessibilityHidden(true)
            Text("\(handled) of \(total)", bundle: .module)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(GwydionColor.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Edition progress: \(handled) of \(total) handled", bundle: .module))
    }
}

/// Full-width message used for empty, offline, error and completion states.
public struct StateMessage<Actions: View>: View {
    private let title: Text
    private let message: Text
    private let systemImage: String
    private let actions: Actions

    public init(
        _ title: Text,
        message: Text,
        systemImage: String,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actions = actions()
    }

    public var body: some View {
        // At large accessibility text sizes a long message can be taller than the screen; it then scrolls
        // instead of running under the tab bar with its actions out of reach.
        ViewThatFits(in: .vertical) {
            unavailable
            ScrollView {
                unavailable
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var unavailable: some View {
        ContentUnavailableView {
            Label { title } icon: { Image(systemName: systemImage) }
        } description: {
            message
        } actions: {
            actions
        }
    }
}

/// Centers scrolling content in a readable column (GWYDION.md §5: 560–720pt on large screens)
/// while keeping the whole width scrollable.
private struct ReadableColumn: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // At least the phone margin, so inset sections keep their rounded glass edges on iPhone.
            .contentMargins(.horizontal, max(GwydionSpacing.m, (width - GwydionSpacing.readableWidth) / 2), for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension View {
    public func readableColumn() -> some View {
        modifier(ReadableColumn())
    }
}

extension EnvironmentValues {
    /// True when content sits on an accent-filled background (e.g. a selected list row), so text,
    /// glyphs and status labels switch to the canvas colour to keep contrast.
    @Entry public var gwydionOnAccent: Bool = false
}
