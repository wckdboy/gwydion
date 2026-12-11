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

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: sourceTitle)
                Text(sourceTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                    .lineLimit(1)
                if let author = item.author {
                    Text(verbatim: "· \(author)")
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: GwydionSpacing.xs)
                Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
            }
            Text(item.title)
                .font(.headline)
                .foregroundStyle(state == .unread || state == nil ? GwydionColor.ink : GwydionColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !item.summary.isEmpty, item.summary != item.title {
                Text(item.summary)
                    .font(.subheadline)
                    .foregroundStyle(GwydionColor.muted)
                    .lineLimit(3)
            }
            HStack(spacing: GwydionSpacing.s) {
                switch state {
                case .read?: StatusLabel(Text("Read", bundle: .module), systemImage: "checkmark.circle", tone: .positive)
                case .skipped?: StatusLabel(Text("Skipped", bundle: .module), systemImage: "forward")
                default: EmptyView()
                }
                if isSaved { StatusLabel(Text("Saved", bundle: .module), systemImage: "bookmark.fill", tone: .positive) }
                if let filterExplanation {
                    StatusLabel(Text(verbatim: filterExplanation), systemImage: "line.3.horizontal.decrease.circle", tone: .caution)
                }
            }
        }
        .padding(.vertical, GwydionSpacing.xs)
        .accessibilityElement(children: .combine)
    }
}

struct Timestamp: View {
    let date: Date
    var isFallback = false

    var body: some View {
        HStack(spacing: 2) {
            if isFallback {
                Image(systemName: "clock.badge.questionmark")
                    .accessibilityLabel(Text("Publication time unknown; showing time received", bundle: .module))
            }
            Text(date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(GwydionColor.muted)
        .help(Text(date, format: .dateTime))
    }
}
