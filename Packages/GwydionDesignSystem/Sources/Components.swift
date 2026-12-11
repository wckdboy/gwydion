import SwiftUI

/// A status label that never relies on colour alone: always icon + text.
public struct StatusLabel: View {
    public enum Tone: Sendable { case neutral, positive, caution, critical }

    private let title: String
    private let systemImage: String
    private let tone: Tone

    public init(_ title: String, systemImage: String, tone: Tone = .neutral) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        Label(title, systemImage: systemImage)
            .font(.footnote)
            .foregroundStyle(color)
            .labelStyle(.titleAndIcon)
    }

    private var color: Color {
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
    private let title: String
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 22

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        Text(verbatim: monogram)
            .font(.caption2.weight(.bold))
            .foregroundStyle(GwydionColor.canvas)
            .frame(width: size, height: size)
            .background(GwydionColor.accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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
            Text("\(handled) of \(total)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(GwydionColor.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Edition progress: \(handled) of \(total) handled"))
    }
}

/// Full-width message used for empty, offline, error and completion states.
public struct StateMessage<Actions: View>: View {
    private let title: String
    private let message: String
    private let systemImage: String
    private let actions: Actions

    public init(
        _ title: String,
        message: String,
        systemImage: String,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actions = actions()
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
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
            .contentMargins(.horizontal, max(0, (width - GwydionSpacing.readableWidth) / 2), for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension View {
    public func readableColumn() -> some View {
        modifier(ReadableColumn())
    }
}
