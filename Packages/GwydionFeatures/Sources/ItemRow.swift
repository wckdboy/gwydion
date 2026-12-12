import GwydionCore
import GwydionDesignSystem
import GwydionNetworking
import SwiftUI

/// Chronological item: source, author, timestamp, title, summary. No popularity scores.
/// `.row` is the compact list row; `.card` is the edition card stream (larger type, more excerpt, its own
/// frosted card with an accent edge when it is the split view's selection).
struct ItemRow: View {
    enum Style { case row, card }

    let item: FeedItem
    let sourceTitle: String
    var state: EditionEntryState?
    var isSaved = false
    var filterExplanation: String?
    var style: Style = .row
    @Environment(\.gwydionCardSelected) private var cardSelected
    @Environment(\.gwydionImagePolicy) private var imagePolicy

    /// The lead image or video poster, unless the post sits behind a content warning or images are off (lists
    /// never offer one-off loads; the reader does). A video shows its poster with a play glyph and duration.
    private var leadImage: Attachment? {
        guard item.contentWarning == nil, imagePolicy != .cacheOnly else { return nil }
        return item.leadVisual
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.gwydionOnAccent) private var onAccent

    private var ink: Color { onAccent ? GwydionColor.canvas : GwydionColor.ink }
    private var muted: Color { onAccent ? GwydionColor.canvas.opacity(0.85) : GwydionColor.muted }

    var body: some View {
        switch style {
        case .row:
            HStack(alignment: .top, spacing: GwydionSpacing.s) {
                content
                if let leadImage, !dynamicTypeSize.isAccessibilitySize {
                    LeadVisual(attachment: leadImage, maxPointSize: Self.thumbnailSize, placeholderRatio: 1, isThumbnail: true)
                        .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.top, GwydionSpacing.xs)
                }
            }
        case .card:
            VStack(alignment: .leading, spacing: GwydionSpacing.s) {
                if let leadImage {
                    LeadVisual(attachment: leadImage, maxPointSize: GwydionSpacing.readableWidth, placeholderRatio: Self.heroRatio(leadImage))
                        .clipShape(RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius - GwydionSpacing.xs, style: .continuous))
                }
                content
                    .padding(.horizontal, GwydionSpacing.xxs)
            }
            .glassCard(padding: GwydionSpacing.s)
                .overlay {
                    if cardSelected {
                        RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius, style: .continuous)
                            .strokeBorder(GwydionColor.accent, lineWidth: 2)
                    }
                }
                .accessibilityAddTraits(cardSelected ? .isSelected : [])
        }
    }

    private static let thumbnailSize: CGFloat = 72

    /// Width / height for a card's hero: the image's own ratio, kept between 4:3 and 2:1 so very tall
    /// or very wide images don't dominate the stream; 16:9 when the source declares no size.
    private static func heroRatio(_ attachment: Attachment) -> CGFloat {
        CGFloat(min(max(attachment.aspectRatio ?? 16.0 / 9.0, 4.0 / 3.0), 2.0))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: style == .card ? GwydionSpacing.s : GwydionSpacing.xs) {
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
                    .lineLimit(style == .card ? 8 : 6)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                headline
                if !item.summary.isEmpty, item.summary != item.title {
                    Text(verbatim: item.summary)
                        .font(style == .card ? .callout : .subheadline)
                        .foregroundStyle(muted)
                        .lineLimit(style == .card ? 5 : 3)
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

    /// Localizes a stored filter reason at display time (every smart filter code, English and Danish);
    /// unknown or legacy text is shown verbatim.
    static func reasonText(_ storedValue: String) -> Text {
        Text(verbatim: SmartFilterReason(storedValue: storedValue).localizedExplanation)
    }

    private var headline: some View {
        Text(verbatim: item.title)
            .font(style == .card ? .title3.weight(.semibold) : .headline)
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

/// A row's or card's lead visual: the image, or a video's poster with a play glyph and duration (issue #44).
private struct LeadVisual: View {
    let attachment: Attachment
    let maxPointSize: CGFloat
    let placeholderRatio: CGFloat
    var isThumbnail = false

    var body: some View {
        if attachment.kind == .video {
            VideoPoster(
                attachment: attachment,
                maxPointSize: maxPointSize,
                placeholderRatio: placeholderRatio,
                glyphSize: isThumbnail ? .small : .regular
            )
        } else {
            RemoteImage(attachment: attachment, maxPointSize: maxPointSize, placeholderRatio: placeholderRatio)
        }
    }
}

/// The long-press preview of an item in Today: source, title and the start of the stored text, so an item can be
/// looked at without opening it (and without marking it read). Uses only cached, sanitized text; no images load.
/// An entry a filter collapsed (and the reader has not shown) previews its title and the filter's reason only:
/// a long press must not reveal what the collapse is hiding.
struct ItemPreview: View {
    let item: FeedItem
    let sourceTitle: String
    /// Set for a collapsed, unexpanded entry: the filter's reason; the body text stays hidden.
    var collapsedReason: String?
    var isCollapsed = false

    private var excerpt: String {
        let body = item.sanitizedBody.isEmpty ? item.summary : item.sanitizedBody
        return String(body.prefix(900))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.s) {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: sourceTitle)
                Text(verbatim: sourceTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                    .lineLimit(1)
                Spacer(minLength: GwydionSpacing.xs)
                Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
            }
            if let warning = item.contentWarning {
                StatusLabel(Text(verbatim: warning), systemImage: "exclamationmark.bubble", tone: .caution)
            } else if isCollapsed {
                if !item.title.isEmpty {
                    Text(verbatim: item.title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(GwydionColor.ink)
                }
                if let collapsedReason {
                    StatusLabel(ItemRow.reasonText(collapsedReason), systemImage: "rectangle.compress.vertical", tone: .caution)
                } else {
                    StatusLabel(Text("Collapsed by a filter", bundle: .module), systemImage: "rectangle.compress.vertical", tone: .caution)
                }
            } else {
                if !item.title.isEmpty {
                    Text(verbatim: item.title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(GwydionColor.ink)
                }
                Text(verbatim: excerpt)
                    .font(.callout)
                    .foregroundStyle(GwydionColor.muted)
                    .lineLimit(12)
            }
        }
        .padding(GwydionSpacing.l)
        .frame(width: 360, alignment: .leading)
        .background(GwydionColor.raised)
    }
}
