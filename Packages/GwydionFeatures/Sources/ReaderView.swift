import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Offline reader for sanitized, script-free text. Remote media is never loaded automatically.
struct ReaderView: View {
    let model: AppModel
    let itemID: String
    /// Called after the entry is marked read or skipped (split view uses it to advance).
    var onHandled: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    @State private var revealed = false

    var body: some View {
        Group {
            if let item = model.itemsByID[itemID] {
                article(item)
            } else {
                StateMessage(
                    Text("Item unavailable", bundle: .module),
                    message: Text("This item was removed by its source or when the source was deleted.", bundle: .module),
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
        .toolbar(sizeClass == .compact ? .hidden : .automatic, for: .tabBar)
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

                if !item.title.isEmpty {
                    Text(verbatim: item.title)
                        .font(GwydionTypography.headline(serif: serif))
                        .foregroundStyle(GwydionColor.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                if let attribution = item.attribution {
                    Label { Text(verbatim: attribution) } icon: { Image(systemName: "arrow.2.squarepath") }
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }

                VStack(alignment: .leading, spacing: 2) {
                    if let author = item.author {
                        Text(author).font(.subheadline)
                    }
                    Text(item.publishedAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.footnote)
                    if item.publishedAtFallback {
                        Text("The source gave no usable publication time; this is when Gwydion received it.", bundle: .module)
                            .font(.footnote)
                    }
                }
                .foregroundStyle(GwydionColor.muted)

                if let warning = item.contentWarning {
                    StatusLabel(Text(verbatim: warning), systemImage: "exclamationmark.bubble", tone: .caution)
                    if !revealed {
                        Button(LocalizedStringResource("Show content", bundle: .module)) { revealed = true }
                            .buttonStyle(.bordered)
                            .frame(minHeight: GwydionSpacing.touchTarget)
                    }
                }

                Divider().overlay(GwydionColor.line)

                ForEach(Array((item.contentWarning == nil || revealed ? paragraphs(item) : []).enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(GwydionTypography.body(serif: serif))
                        .foregroundStyle(GwydionColor.ink)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                }

                if item.isLikelyPartial {
                    StatusLabel(
                        Text("This source provides an excerpt. The full article is on the original site.", bundle: .module),
                        systemImage: "text.badge.minus"
                    )
                }
                if item.hasRemoteMedia {
                    StatusLabel(
                        Text("Images and media from this article were not loaded, to block tracking.", bundle: .module),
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
                    Label(LocalizedStringResource("Open original", bundle: .module), systemImage: "safari")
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
            Label(
                model.isSaved(item.id) ? LocalizedStringResource("Saved", bundle: .module) : LocalizedStringResource("Save", bundle: .module),
                systemImage: model.isSaved(item.id) ? "bookmark.fill" : "bookmark"
            )
        }
        .keyboardShortcut("s", modifiers: .command)
        if let entry {
            if entry.completionState == .unread {
                Button {
                    Task {
                        await model.setState(.read, itemID: item.id)
                        onHandled()
                    }
                } label: {
                    Label(LocalizedStringResource("Mark read", bundle: .module), systemImage: "checkmark")
                }
                .keyboardShortcut(.return, modifiers: .command)
                Button {
                    Task {
                        await model.setState(.skipped, itemID: item.id)
                        onHandled()
                    }
                } label: {
                    Label(LocalizedStringResource("Skip", bundle: .module), systemImage: "forward")
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            } else {
                Button {
                    Task { await model.reopenAfterUndo(itemID: item.id) }
                } label: {
                    Label(
                        entry.completionState == .read
                            ? LocalizedStringResource("Read · Undo", bundle: .module)
                            : LocalizedStringResource("Skipped · Undo", bundle: .module),
                        systemImage: "arrow.uturn.backward"
                    )
                }
            }
        }
    }
}
