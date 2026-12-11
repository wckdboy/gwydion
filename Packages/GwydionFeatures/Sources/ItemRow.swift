import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Compact chronological list row: source, author, timestamp, title, summary. No popularity scores.
struct ItemRow: View {
    let item: FeedItem
    let sourceTitle: String
    var state: EditionEntryState?
    var isSaved = false
    var filterExplanation: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.gwydionOnAccent) private var onAccent

    private var ink: Color { onAccent ? GwydionColor.canvas : GwydionColor.ink }
    private var muted: Color { onAccent ? GwydionColor.canvas.opacity(0.85) : GwydionColor.muted }

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            metadata
            if let attribution = item.attribution {
                Label { Text(verbatim: attribution) } icon: { Image(systemName: "arrow.2.squarepath") }
                    .font(.caption)
                    .foregroundStyle(muted)
            }
            if let warning = item.contentWarning {
                // Content behind a warning stays collapsed in lists; the reader reveals it on request.
                StatusLabel(Text(verbatim: warning), systemImage: "exclamationmark.bubble", tone: .caution)
                if !item.title.isEmpty { headline }
            } else if item.title.isEmpty {
                // Social posts have no title: the post text is the primary line.
                Text(verbatim: item.summary)
                    .font(.body)
                    .foregroundStyle(state == .unread || state == nil ? ink : muted)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                headline
                if !item.summary.isEmpty, item.summary != item.title {
                    Text(verbatim: item.summary)
                        .font(.subheadline)
                        .foregroundStyle(muted)
                        .lineLimit(3)
                }
            }
            HStack(spacing: GwydionSpacing.s) {
                switch state {
                case .read?: StatusLabel(Text("Read", bundle: .module), systemImage: "checkmark.circle", tone: .positive)
                case .skipped?: StatusLabel(Text("Skipped", bundle: .module), systemImage: "forward")
                default: EmptyView()
                }
                if isSaved { StatusLabel(Text("Saved", bundle: .module), systemImage: "bookmark.fill", tone: .positive) }
                if let filterExplanation {
                    StatusLabel(Self.reasonText(filterExplanation), systemImage: "line.3.horizontal.decrease.circle", tone: .caution)
                }
            }
        }
        .padding(.vertical, GwydionSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    /// Source, author and time. At accessibility text sizes they stack so neither the source nor the
    /// author is truncated to a few letters; otherwise they share one line.
    @ViewBuilder
    private var metadata: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
                HStack(spacing: GwydionSpacing.xs) {
                    SourceGlyph(title: sourceTitle)
                    sourceLabel.fixedSize(horizontal: false, vertical: true)
                }
                if let author = item.author { authorLabel(author).fixedSize(horizontal: false, vertical: true) }
                Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
            }
        } else {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: sourceTitle)
                sourceLabel.lineLimit(1)
                if let author = item.author {
                    // A separate separator keeps it between source and author in right-to-left layouts;
                    // inside the (often left-to-right) author string it would land on the wrong side.
                    Text(verbatim: "·")
                        .font(.footnote)
                        .foregroundStyle(muted)
                        .accessibilityHidden(true)
                    authorLabel(author).lineLimit(1)
                }
                Spacer(minLength: GwydionSpacing.xs)
                Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
            }
        }
    }

    private var sourceLabel: some View {
        Text(verbatim: sourceTitle)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(ink)
    }

    private func authorLabel(_ author: String) -> some View {
        Text(verbatim: author)
            .font(.footnote)
            .foregroundStyle(muted)
    }

    /// Localizes a stored `FilterReason` at display time; unknown or legacy text is shown verbatim.
    static func reasonText(_ storedValue: String) -> Text {
        switch FilterReason(storedValue: storedValue) {
        case let .mutedKeyword(keyword): return Text("Matches muted keyword “\(keyword)”", bundle: .module)
        case let .unrecognized(text): return Text(verbatim: text)
        }
    }

    private var headline: some View {
        Text(verbatim: item.title)
            .font(.headline)
            .foregroundStyle(state == .unread || state == nil ? ink : muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Timestamp: View {
    let date: Date
    var isFallback = false
    @Environment(\.gwydionOnAccent) private var onAccent

    var body: some View {
        HStack(spacing: 2) {
            if isFallback {
                Image(systemName: "clock.badge.questionmark")
                    .accessibilityLabel(Text("Publication time unknown; showing time received", bundle: .module))
            }
            Text(date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(onAccent ? GwydionColor.canvas.opacity(0.85) : GwydionColor.muted)
        .help(Text(date, format: .dateTime))
    }
}
