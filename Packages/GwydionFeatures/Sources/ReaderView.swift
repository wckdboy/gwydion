import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Offline reader for sanitized, script-free text. Images load through the image pipeline per "Load images"; video
/// and audio stream only when tapped, per "Play video" (issue #44); other remote media never loads.
///
/// With `pageIDs` (a frozen edition, or the current list) the reader pages horizontally between items, never
/// beyond that list: swipe, the previous/next buttons, or ←/→. Marking an item read or skipped moves on to the
/// next unread item in the list.
struct ReaderView: View {
    let model: AppModel
    let itemID: String
    /// Items the reader can page through, in list order. Empty or one item: a single page.
    var pageIDs: [String] = []
    /// Called when the visible item changes by paging (split view keeps the list selection in sync).
    var onPageChange: (String) -> Void = { _ in }
    /// Called after the entry is marked read or skipped when there is no page list to advance within.
    var onHandled: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appChrome) private var appChrome
    @State private var currentID: String?

    private var activeID: String { currentID ?? itemID }
    /// Paging only while the shown item is still in the list; if a refresh drops it, the reader falls back to
    /// that single item, so the toolbar always acts on what is on screen.
    private var isPaging: Bool { pageIDs.count > 1 && pageIDs.contains(activeID) }

    var body: some View {
        Group {
            if isPaging {
                pager
            } else {
                // A new identity per item, so one article's revealed warning or image never carries over.
                ReaderPage(model: model, itemID: activeID).id(activeID)
            }
        }
        .gwydionBackdrop()
        // Listen's now-playing strip (issue #54), above the reader's bottom bar while an article is being read. As a
        // safe-area bar the article gets a bottom inset of the strip's height, so its end scrolls clear of the strip
        // and the toolbar. The pages' own scroll views soften only the toolbar's edge, so the strip brings its own:
        // a material band that fades in above it and runs down under the toolbar, so text scrolling past never
        // shows between the strip and the bar.
        .safeAreaBar(edge: .bottom) {
            ListenStrip(listening: model.listening)
                .padding(.horizontal, GwydionSpacing.s)
                .padding(.bottom, GwydionSpacing.xs)
                .frame(maxWidth: .infinity)
                .background {
                    if model.listening.isActive { ListenStripEdge() }
                }
        }
        .animation(reduceMotion ? nil : .snappy, value: model.listening.isActive)
        .navigationTitle(positionTitle)
        .toolbar {
            if let item = model.itemsByID[activeID] {
                #if os(iOS)
                readerBar(item)
                #else
                ToolbarItemGroup(placement: .primaryAction) { stateButtons(item) }
                #endif
            }
            #if !os(iOS)
            if isPaging {
                ToolbarItemGroup(placement: .primaryAction) {
                    previousButton
                    nextButton
                }
            }
            #endif
            if let item = model.itemsByID[activeID] {
                ToolbarItem(placement: .secondaryAction) {
                    Menu {
                        MuteMenuItems(model: model, item: item)
                    } label: {
                        Label(LocalizedStringResource("More", bundle: .module), systemImage: "ellipsis")
                    }
                }
            }
        }
        .onChange(of: itemID) { _, newValue in currentID = newValue }
        .onAppear {
            appChrome?.readerOpened()
            PerformanceSignposts.endReaderOpen()
        }
        .onDisappear { appChrome?.readerClosed() }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(sizeClass == .compact ? .hidden : .automatic, for: .tabBar)
        #endif
    }

    // MARK: Paging

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pageIDs, id: \.self) { id in
                    ReaderPage(model: model, itemID: id)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: Binding(
            get: { activeID },
            set: { id in
                guard let id, id != activeID else { return }
                currentID = id
                onPageChange(id)
            }
        ))
    }

    private var pageIndex: Int? { pageIDs.firstIndex(of: activeID) }

    /// "4 of 12" while paging through a list; no title for a single item.
    private var positionTitle: Text {
        guard isPaging, let pageIndex else { return Text(verbatim: "") }
        return Text("\(pageIndex + 1) of \(pageIDs.count)", bundle: .module)
    }

    private var previousButton: some View {
        Button {
            move(by: -1)
        } label: {
            Label(LocalizedStringResource("Previous item", bundle: .module), systemImage: "chevron.backward")
        }
        .keyboardShortcut(.leftArrow, modifiers: [])
        .disabled((pageIndex ?? 0) == 0)
    }

    private var nextButton: some View {
        Button {
            move(by: 1)
        } label: {
            Label(LocalizedStringResource("Next item", bundle: .module), systemImage: "chevron.forward")
        }
        .keyboardShortcut(.rightArrow, modifiers: [])
        .disabled((pageIndex ?? pageIDs.count) >= pageIDs.count - 1)
    }

    #if os(iOS)
    /// The reader's bottom glass bar (iPhone and the iPad detail column):
    /// Previous · [Mark read | Skip] · [Save | Share] · Next. Related actions share one capsule; keyboard
    /// shortcuts: ← → page, ⌘↩ mark read, ⌘→ skip, ⌘S save.
    @ToolbarContentBuilder
    private func readerBar(_ item: FeedItem) -> some ToolbarContent {
        if isPaging {
            ToolbarItem(placement: .bottomBar) { previousButton }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        if entry != nil {
            ToolbarItemGroup(placement: .bottomBar) { handlingButtons(item) }
            ToolbarSpacer(.fixed, placement: .bottomBar)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            saveButton(item)
            if let url = item.canonicalURL {
                ShareLink(item: url) {
                    Label(LocalizedStringResource("Share", bundle: .module), systemImage: "square.and.arrow.up")
                }
            }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        if isPaging {
            ToolbarItem(placement: .bottomBar) { nextButton }
        }
    }
    #endif

    private func move(by offset: Int) {
        guard let index = pageIndex, pageIDs.indices.contains(index + offset) else { return }
        show(pageIDs[index + offset])
    }

    private func show(_ id: String) {
        if reduceMotion {
            currentID = id
        } else {
            withAnimation(.snappy) { currentID = id }
        }
        onPageChange(id)
    }

    /// After read/skip: the next unread item after this one in the page list; otherwise stay (the list is
    /// finite, so the reader never wraps around or pulls in new items).
    private func advanceAfterHandling(_ handledID: String) {
        guard isPaging else {
            onHandled()
            return
        }
        // Only move on when the change actually landed (errors surface as an alert and keep the page).
        // …and only if the reader is still on that item (the user may have paged away meanwhile).
        guard activeID == handledID, state(of: handledID) != .unread,
              let index = pageIDs.firstIndex(of: handledID) else { return }
        let next = pageIDs[(index + 1)...].first { state(of: $0) == .unread }
        if let next { show(next) }
    }

    /// Edition state for edition items; outside the edition (All, search), the item's own read/skip state.
    private func state(of id: String) -> EditionEntryState {
        if let entry = model.edition?.entries.first(where: { $0.itemID == id }) { return entry.completionState }
        let state = model.itemStates[id]
        if state?.readAt != nil { return .read }
        if state?.skippedAt != nil { return .skipped }
        return .unread
    }

    private var entry: EditionEntry? {
        model.edition?.entries.first { $0.itemID == activeID }
    }
}

/// The soft edge behind the reader's Listen strip: blurred, fading in from above the strip, down under the toolbar.
/// With Reduce Transparency the material turns opaque by itself.
private struct ListenStripEdge: View {
    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.3)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .padding(.top, -GwydionSpacing.l)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One article page: sanitized text, metadata and the link to the original.
private struct ReaderPage: View {
    let model: AppModel
    let itemID: String
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @State private var viewer: MediaViewerRequest?
    /// Body rhythm that grows with Dynamic Type: air between lines and a clear pause between paragraphs.
    @ScaledMetric(relativeTo: .body) private var lineSpacing: CGFloat = 5
    @ScaledMetric(relativeTo: .body) private var paragraphSpacing: CGFloat = 14

    var body: some View {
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
                    HStack(spacing: GwydionSpacing.xxs) {
                        Text(item.publishedAt, format: .dateTime.year().month().day().hour().minute())
                        if let minutes = model.readingMinutes(for: item) {
                            Text(verbatim: "·").accessibilityHidden(true)
                            Text("\(minutes) min read", bundle: .module)
                                .accessibilityLabel(Text("\(minutes) minutes to read", bundle: .module))
                        }
                    }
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
                            .gwydionSecondaryButton()
                            .frame(minHeight: GwydionSpacing.touchTarget)
                    }
                }

                // A labelled or collapsed entry keeps its filter reason visible while reading.
                if let reason = model.edition?.entries.first(where: { $0.itemID == item.id })?.filterExplanation {
                    StatusLabel(ItemRow.reasonText(reason), systemImage: "line.3.horizontal.decrease.circle", tone: .caution)
                }

                // Listen (issue #54): only once the text itself is on screen.
                if item.contentWarning == nil || revealed, let script = model.listenScript(for: item, sourceTitle: source?.title ?? "") {
                    ListenButton(listening: model.listening, script: script)
                }

                if let lead = shownMedia(item).first {
                    readerMedia(lead, in: item)
                }

                Divider().overlay(GwydionColor.line)

                VStack(alignment: .leading, spacing: paragraphSpacing) {
                    let spoken = spokenParagraph(for: item)
                    ForEach(Array((item.contentWarning == nil || revealed ? ReaderText.paragraphs(of: item) : []).enumerated()), id: \.offset) { index, paragraph in
                        Text(paragraph)
                            .font(GwydionTypography.body(serif: serif))
                            .foregroundStyle(GwydionColor.ink)
                            .lineSpacing(lineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            // The paragraph Listen is reading: a quiet wash plus an edge bar, so it is not colour only.
                            .background {
                                if spoken == index {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(GwydionColor.accent.opacity(0.14))
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(GwydionColor.accent).frame(width: 3)
                                        }
                                        .padding(.horizontal, -GwydionSpacing.xs)
                                        .padding(.vertical, -GwydionSpacing.xxs)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: spokenParagraph(for: item))

                if item.isLikelyPartial {
                    StatusLabel(
                        Text("This source provides an excerpt. The full article is on the original site.", bundle: .module),
                        systemImage: "text.badge.minus"
                    )
                }
                ForEach(shownMedia(item).dropFirst(), id: \.id) { attachment in
                    readerMedia(attachment, in: item)
                }
                if item.hasRemoteMedia && shownMedia(item).isEmpty && (item.contentWarning == nil || revealed) {
                    StatusLabel(
                        Text("Embedded media from this article was not loaded, to block tracking.", bundle: .module),
                        systemImage: "photo.badge.exclamationmark"
                    )
                }

                actions(item)
            }
            .padding(GwydionSpacing.l)
            .frame(maxWidth: GwydionSpacing.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .glassScrollEdges()
        .mediaViewer($viewer)
    }

    /// Images, video and audio in source order (the lead visual first); hidden behind a content warning until
    /// the reader reveals it.
    private func shownMedia(_ item: FeedItem) -> [Attachment] {
        guard item.contentWarning == nil || revealed else { return [] }
        let media = item.attachments.filter { [.image, .video, .audio].contains($0.kind) }
        guard let lead = item.leadVisual, let index = media.firstIndex(of: lead) else { return media }
        var ordered = media
        ordered.remove(at: index)
        return [lead] + ordered
    }

    @ViewBuilder
    private func readerMedia(_ attachment: Attachment, in item: FeedItem) -> some View {
        switch attachment.kind {
        case .video, .audio:
            PlayableMedia(attachment: attachment, originalURL: item.canonicalURL)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        default:
            // Tap opens the full-screen viewer (zoom, gallery, alt text).
            Button {
                let images = item.imageAttachments
                viewer = MediaViewerRequest(images: images, index: images.firstIndex(of: attachment) ?? 0)
            } label: {
                readerImage(attachment)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the image full screen", bundle: .module))
            .accessibilityIdentifier("reader-image")
        }
    }

    /// A full-width article image at its own aspect ratio (tall images capped), with alt text for VoiceOver.
    private func readerImage(_ attachment: Attachment) -> some View {
        let ratio = CGFloat(max(attachment.aspectRatio ?? 16.0 / 9.0, 0.75))
        // Full image, never cropped: it reserves the declared ratio while loading, then takes its own.
        return RemoteImage(
            attachment: attachment,
            maxPointSize: GwydionSpacing.readableWidth,
            contentMode: .fit,
            usesPreview: false,
            offersOneOffLoad: true,
            placeholderRatio: ratio,
            adoptsImageRatio: true
        )
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func spokenParagraph(for item: FeedItem) -> Int? {
        model.listening.isListening(to: item.id) ? model.listening.currentParagraphIndex : nil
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
                .gwydionSecondaryButton()
                Text(url.host ?? url.absoluteString)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
        }
        .padding(.top, GwydionSpacing.m)
    }
}

extension ReaderView {
    @ViewBuilder
    private func stateButtons(_ item: FeedItem) -> some View {
        saveButton(item)
        handlingButtons(item)
    }

    private func saveButton(_ item: FeedItem) -> some View {
        Button {
            Task { await model.toggleSaved(item) }
        } label: {
            Label(
                model.isSaved(item.id) ? LocalizedStringResource("Saved", bundle: .module) : LocalizedStringResource("Save", bundle: .module),
                systemImage: model.isSaved(item.id) ? "bookmark.fill" : "bookmark"
            )
        }
        .keyboardShortcut("s", modifiers: .command)
    }

    /// Mark read and Skip for an unread edition entry, or Undo once it is handled. Nothing outside the edition.
    @ViewBuilder
    private func handlingButtons(_ item: FeedItem) -> some View {
        if let entry {
            if entry.completionState == .unread {
                Button {
                    Task {
                        await model.setState(.read, itemID: item.id)
                        advanceAfterHandling(item.id)
                    }
                } label: {
                    Label(LocalizedStringResource("Mark read", bundle: .module), systemImage: "checkmark")
                }
                .keyboardShortcut(.return, modifiers: .command)
                Button {
                    Task {
                        await model.setState(.skipped, itemID: item.id)
                        advanceAfterHandling(item.id)
                    }
                } label: {
                    Label(LocalizedStringResource("Skip", bundle: .module), systemImage: "forward")
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            } else {
                Button {
                    Task { await model.reopenAfterUndo(itemID: item.id) }
                } label: {
                    // The glyph says what happened (read ✓ or skipped ⏩) and the word says what a tap does, so the
                    // state is visible without VoiceOver and the bar still fits Previous, Save, Share and Next.
                    // A plain stack, because toolbars draw a `Label` as its icon only.
                    let title = entry.completionState == .read
                        ? LocalizedStringResource("Read · Undo", bundle: .module)
                        : LocalizedStringResource("Skipped · Undo", bundle: .module)
                    HStack(spacing: GwydionSpacing.xxs) {
                        Image(systemName: entry.completionState == .read ? "checkmark" : "forward").accessibilityHidden(true)
                        Text("Undo", bundle: .module)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(title))
                }
            }
        }
    }
}
