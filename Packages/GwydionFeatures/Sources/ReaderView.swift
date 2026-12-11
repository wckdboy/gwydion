import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Offline reader for sanitized, script-free text. Remote media is never loaded automatically.
struct ReaderView: View {
    let model: AppModel
    let itemID: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let item = model.itemsByID[itemID] {
                article(item)
            } else {
                StateMessage(
                    "Item unavailable",
                    message: "This item was removed by its source or when the source was deleted.",
                    systemImage: "doc.questionmark"
                )
            }
        }
        .background(GwydionColor.canvas)
        .toolbar {
            if let item = model.itemsByID[itemID] {
                #if os(iOS)
                ToolbarItemGroup(placement: .bottomBar) { stateButtons(item) }
                #else
                ToolbarItemGroup(placement: .primaryAction) { stateButtons(item) }
                #endif
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }

    private var entry: EditionEntry? {
        model.edition?.entries.first { $0.itemID == itemID }
    }

    private func article(_ item: FeedItem) -> some View {
        let serif = model.preferences.useSerifBody
        let source = model.source(for: item)
        return ScrollView {
            VStack(alignment: .leading, spacing: GwydionSpacing.m) {
                HStack(spacing: GwydionSpacing.xs) {
                    SourceGlyph(title: source?.title ?? "")
                    Text(source?.title ?? "")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(GwydionColor.ink)

                Text(item.title)
                    .font(GwydionTypography.headline(serif: serif))
                    .foregroundStyle(GwydionColor.ink)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 2) {
                    if let author = item.author {
                        Text(author).font(.subheadline)
                    }
                    Text(item.publishedAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.footnote)
                    if item.publishedAtFallback {
                        Text("The source gave no usable publication time; this is when Gwydion received it.")
                            .font(.footnote)
                    }
                }
                .foregroundStyle(GwydionColor.muted)

                if let warning = item.contentWarning {
                    StatusLabel(warning, systemImage: "exclamationmark.bubble", tone: .caution)
                }

                Divider().overlay(GwydionColor.line)

                ForEach(Array(paragraphs(item).enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(GwydionTypography.body(serif: serif))
                        .foregroundStyle(GwydionColor.ink)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                }

                if item.isLikelyPartial {
                    StatusLabel(
                        "This source provides an excerpt. The full article is on the original site.",
                        systemImage: "text.badge.minus"
                    )
                }
                if item.hasRemoteMedia {
                    StatusLabel(
                        "Images and media from this article were not loaded, to block tracking.",
                        systemImage: "photo.badge.exclamationmark"
                    )
                }

                actions(item)
            }
            .padding(GwydionSpacing.l)
            .frame(maxWidth: GwydionSpacing.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func paragraphs(_ item: FeedItem) -> [String] {
        let body = item.sanitizedBody.isEmpty ? item.summary : item.sanitizedBody
        return body.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    @ViewBuilder
    private func actions(_ item: FeedItem) -> some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.s) {
            if let url = item.canonicalURL {
                Button {
                    openURL(url)
                } label: {
                    Label("Open original", systemImage: "safari")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .buttonStyle(.bordered)
                Text(url.host ?? url.absoluteString)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
        }
        .padding(.top, GwydionSpacing.m)
    }

    @ViewBuilder
    private func stateButtons(_ item: FeedItem) -> some View {
        Button {
            Task { await model.toggleSaved(item) }
        } label: {
            Label(model.isSaved(item.id) ? "Saved" : "Save", systemImage: model.isSaved(item.id) ? "bookmark.fill" : "bookmark")
        }
        if let entry {
            if entry.completionState == .unread {
                Button {
                    Task { await model.setState(.read, itemID: item.id) }
                } label: {
                    Label("Mark read", systemImage: "checkmark")
                }
                Button {
                    Task { await model.setState(.skipped, itemID: item.id) }
                } label: {
                    Label("Skip", systemImage: "forward")
                }
            } else {
                Button {
                    Task { await model.reopenAfterUndo(itemID: item.id) }
                } label: {
                    Label(entry.completionState == .read ? "Read · Undo" : "Skipped · Undo", systemImage: "arrow.uturn.backward")
                }
            }
        }
    }
}
