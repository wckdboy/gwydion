import GwydionCore
import GwydionDesignSystem
import SwiftUI

// Issue #44: a full-screen, vertically paged way through the current edition. It looks like a vertical video
// feed but keeps every edition rule (GWYDION.md §4):
// - It pages through the frozen edition only, in edition order, captured when it opens. Nothing is appended,
//   reordered or recommended, and it ends on a completion page.
// - Paging never changes an item's state. Only Mark read and Skip do, and only then does it move on, to the
//   next unread entry (as the reader does). Paging past an item leaves it unread.
// - Video plays only on tap and stops when its page leaves the screen; nothing plays the next item.
// - No streaks, counters beyond "3 of 12", or prompts to start another edition from here.

/// One immersive session: the frozen page list and where it starts.
struct ImmersiveSession: Identifiable, Equatable {
    let id = UUID()
    let pageIDs: [String]
    let startID: String?
}

extension View {
    /// Presents immersive mode full screen while `session` is set.
    @ViewBuilder
    func immersiveEdition(_ session: Binding<ImmersiveSession?>, model: AppModel) -> some View {
        #if os(iOS)
        fullScreenCover(item: session) { ImmersiveView(model: model, session: $0) }
        #else
        sheet(item: session) { ImmersiveView(model: model, session: $0).frame(minWidth: 520, minHeight: 720) }
        #endif
    }
}

/// Today's toolbar button. Only offered while an edition with visible entries exists.
struct ImmersiveButton: View {
    let model: AppModel
    @Binding var session: ImmersiveSession?

    var body: some View {
        Button {
            guard let edition = model.edition else { return }
            let ids = edition.visibleEntries.map(\.itemID)
            let firstUnread = edition.visibleEntries.first { $0.completionState == .unread }?.itemID
            session = ImmersiveSession(pageIDs: ids, startID: firstUnread ?? ids.first)
        } label: {
            Label(LocalizedStringResource("Full screen", bundle: .module), systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
        }
        .disabled((model.edition?.visibleEntries.isEmpty ?? true))
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .accessibilityIdentifier("today-immersive")
    }
}

struct ImmersiveView: View {
    let model: AppModel
    let session: ImmersiveSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: String?
    @State private var viewer: MediaViewerRequest?
    @State private var reading: ArticleRequest?

    static let completionID = "immersive-completion"

    private struct ArticleRequest: Identifiable { let id: String }

    private var pageIDs: [String] { session.pageIDs }
    private var pageIndex: Int? { position.flatMap { pageIDs.firstIndex(of: $0) } }

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            ZStack(alignment: .top) {
                pager(insets: insets)
                    .ignoresSafeArea()
                topBar
                    .padding(.horizontal, GwydionSpacing.m)
                    .padding(.top, GwydionSpacing.xs)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear {
            if position == nil { position = session.startID ?? pageIDs.first ?? Self.completionID }
        }
        .mediaViewer($viewer)
        .sheet(item: $reading) { request in
            NavigationStack {
                ReaderView(model: model, itemID: request.id, onHandled: {
                    reading = nil
                    advance(after: request.id)
                })
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(LocalizedStringResource("Done", bundle: .module)) { reading = nil }
                    }
                }
            }
        }
        .accessibilityAction(.escape) { dismiss() }
    }

    private func pager(insets: EdgeInsets) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(pageIDs, id: \.self) { id in
                    ImmersivePage(
                        model: model,
                        itemID: id,
                        insets: insets,
                        isActive: position == id,
                        onHandled: { advance(after: id) },
                        openViewer: { viewer = $0 },
                        openArticle: { reading = ArticleRequest(id: id) }
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                }
                ImmersiveCompletionPage(
                    model: model,
                    pageIDs: pageIDs,
                    goToFirstUnread: { if let id = firstUnread(after: nil) { show(id) } },
                    done: { dismiss() }
                )
                .containerRelativeFrame([.horizontal, .vertical])
                .id(Self.completionID)
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position, anchor: .top)
        .scrollIndicators(.hidden)
        .background(Color.black)
    }

    private var topBar: some View {
        HStack(spacing: GwydionSpacing.xs) {
            Button { dismiss() } label: {
                Label(LocalizedStringResource("Close", bundle: .module), systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("immersive-close")
            Spacer(minLength: GwydionSpacing.xs)
            if let pageIndex {
                Text("\(pageIndex + 1) of \(pageIDs.count)", bundle: .module)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, GwydionSpacing.s)
                    .frame(minHeight: GwydionSpacing.touchTarget)
                    .glassEffect(.regular, in: Capsule())
                    .accessibilityIdentifier("immersive-position")
            }
            Button { move(by: -1) } label: {
                Label(LocalizedStringResource("Previous item", bundle: .module), systemImage: "chevron.up")
                    .labelStyle(.iconOnly)
                    .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.upArrow, modifiers: [])
            .disabled(currentIndex == 0)
            Button { move(by: 1) } label: {
                Label(LocalizedStringResource("Next item", bundle: .module), systemImage: "chevron.down")
                    .labelStyle(.iconOnly)
                    .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.downArrow, modifiers: [])
            .disabled(position == Self.completionID)
            .accessibilityIdentifier("immersive-next")
        }
    }

    /// Index in pages including the completion page at the end.
    private var currentIndex: Int {
        if position == Self.completionID { return pageIDs.count }
        return pageIndex ?? 0
    }

    private func move(by offset: Int) {
        let target = currentIndex + offset
        if target >= pageIDs.count {
            show(Self.completionID)
        } else if pageIDs.indices.contains(target) {
            show(pageIDs[target])
        }
    }

    private func show(_ id: String) {
        if reduceMotion {
            position = id
        } else {
            withAnimation(.snappy) { position = id }
        }
    }

    /// After Mark read or Skip: the next unread entry after this one, or the completion page. Never wraps
    /// around and never adds anything; earlier unread entries are offered on the completion page.
    private func advance(after handledID: String) {
        // Only when the change landed (errors keep the page) and the user is still on that page.
        guard position == handledID, state(of: handledID) != .unread else { return }
        show(firstUnread(after: handledID) ?? Self.completionID)
    }

    private func firstUnread(after id: String?) -> String? {
        let start = id.flatMap { pageIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        guard start <= pageIDs.count else { return nil }
        return pageIDs[start...].first { state(of: $0) == .unread }
    }

    private func state(of id: String) -> EditionEntryState {
        model.edition?.entries.first { $0.itemID == id }?.completionState ?? .unread
    }
}

/// One post, full bleed: the lead image or video poster over a blurred copy of itself, a scrim, and a glass
/// panel with source, text, time and actions. Posts without media, behind a content warning or collapsed by a
/// filter use the graphite backdrop and show their text larger.
private struct ImmersivePage: View {
    let model: AppModel
    let itemID: String
    let insets: EdgeInsets
    let isActive: Bool
    let onHandled: () -> Void
    let openViewer: (MediaViewerRequest) -> Void
    let openArticle: () -> Void
    @State private var revealed = false
    @State private var panelHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The top bar's glass buttons (44 pt plus their glass padding) and its spacing.
    private static let topBarHeight: CGFloat = 72

    /// Portrait images fill the page edge to edge (cropping a little at the sides); others fit, over a blurred
    /// copy of themselves, so nothing important is cut off. The viewer always shows the whole image.
    private static func fillsPage(_ visual: Attachment) -> Bool {
        visual.kind == .image && (visual.aspectRatio ?? 1) <= 0.8
    }

    var body: some View {
        if let item = model.itemsByID[itemID] {
            page(item)
        } else {
            StateMessage(
                Text("Item unavailable", bundle: .module),
                message: Text("This item was removed by its source or when the source was deleted.", bundle: .module),
                systemImage: "doc.questionmark"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gwydionBackdrop()
        }
    }

    private var entry: EditionEntry? {
        model.edition?.entries.first { $0.itemID == itemID }
    }

    private func isHidden(_ item: FeedItem) -> Bool {
        (item.contentWarning != nil || entry?.filterAction == .collapse) && !revealed
    }

    private func visual(_ item: FeedItem) -> Attachment? {
        isHidden(item) ? nil : item.leadVisual
    }

    private func page(_ item: FeedItem) -> some View {
        GeometryReader { proxy in
            let visual = visual(item)
            ZStack(alignment: .bottom) {
                backdrop(visual, size: proxy.size)
                if let visual {
                    let fills = Self.fillsPage(visual)
                    foreground(visual, item: item, size: proxy.size, fills: fills)
                        .padding(.top, fills ? 0 : insets.top + Self.topBarHeight)
                        .padding(.bottom, fills ? 0 : panelHeight + GwydionSpacing.s)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    // Scrim: keeps the panel legible on bright images, under the panel only.
                    LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(proxy.size.height, panelHeight + insets.bottom + 120))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                panel(item, hasVisual: visual != nil, maxTextHeight: proxy.size.height * (visual == nil ? 0.55 : 0.32))
                    .frame(maxWidth: GwydionSpacing.readableWidth)
                    .padding(.horizontal, GwydionSpacing.m)
                    .padding(.bottom, insets.bottom + GwydionSpacing.m)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 + insets.bottom + GwydionSpacing.m }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersive-page")
    }

    // MARK: Media

    @ViewBuilder
    private func backdrop(_ visual: Attachment?, size: CGSize) -> some View {
        let image = visual.flatMap { $0.kind == .image ? $0 : $0.posterImage }
        if let image, size.height > 0 {
            // The page's own ratio, so the blurred copy covers the whole page behind the status bar and panel.
            RemoteImage(attachment: image, maxPointSize: 240, contentMode: .fill, usesPreview: true, placeholderRatio: size.width / size.height)
                .frame(width: size.width, height: size.height)
                .blur(radius: 40)
                .overlay(Color.black.opacity(0.45))
                .clipped()
                .accessibilityHidden(true)
        } else {
            ZStack {
                GwydionBackdrop()
                if visual != nil { Color.black.opacity(0.4) }
            }
        }
    }

    @ViewBuilder
    private func foreground(_ visual: Attachment, item: FeedItem, size: CGSize, fills: Bool) -> some View {
        if visual.kind == .video {
            PlayableMedia(attachment: visual, maxPointSize: max(size.width, size.height), fillsContainer: true, isActive: isActive)
        } else {
            let images = item.imageAttachments
            Button {
                openViewer(MediaViewerRequest(images: images, index: images.firstIndex(of: visual) ?? 0))
            } label: {
                RemoteImage(
                    attachment: visual,
                    maxPointSize: max(size.width, size.height),
                    contentMode: fills ? .fill : .fit,
                    usesPreview: false,
                    placeholderRatio: fills && size.height > 0 ? size.width / size.height : visual.aspectRatio.map { CGFloat($0) },
                    adoptsImageRatio: !fills
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if images.count > 1 {
                        Label { Text(verbatim: "\(images.count)") } icon: { Image(systemName: "square.stack") }
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, GwydionSpacing.xs)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(GwydionSpacing.s)
                            .padding(.top, fills ? insets.top + Self.topBarHeight : 0)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the image full screen", bundle: .module))
            .accessibilityIdentifier("immersive-image")
        }
    }

    // MARK: Panel

    private func panel(_ item: FeedItem, hasVisual: Bool, maxTextHeight: CGFloat) -> some View {
        let source = model.source(for: item)?.title ?? ""
        return VStack(alignment: .leading, spacing: GwydionSpacing.s) {
            ScrollView {
                summary(item, source: source, hasVisual: hasVisual)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxTextHeight)
            .fixedSize(horizontal: false, vertical: true)
            if isHidden(item) {
                Button { revealed = true } label: {
                    Text(item.contentWarning != nil ? "Show content" : "Show", bundle: .module)
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .accessibilityIdentifier("immersive-reveal")
            }
            actions(item)
        }
        .padding(GwydionSpacing.m)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
    }

    private func summary(_ item: FeedItem, source: String, hasVisual: Bool) -> some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: source)
                Text(verbatim: source)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                Spacer(minLength: GwydionSpacing.xs)
                Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
            }
            if let author = item.author {
                Text(verbatim: author)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            if let attribution = item.attribution {
                Label { Text(verbatim: attribution) } icon: { Image(systemName: "arrow.2.squarepath") }
                    .font(.caption)
                    .foregroundStyle(GwydionColor.muted)
            }
            if let warning = item.contentWarning {
                StatusLabel(Text(verbatim: warning), systemImage: "exclamationmark.bubble", tone: .caution)
            }
            if let reason = entry?.filterExplanation {
                StatusLabel(ItemRow.reasonText(reason), systemImage: "line.3.horizontal.decrease.circle", tone: .caution)
            }
            if !item.title.isEmpty {
                Text(verbatim: item.title)
                    .font(hasVisual ? .title3.weight(.semibold) : .title2.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isHidden(item), !item.summary.isEmpty, item.summary != item.title {
                Text(verbatim: item.summary)
                    .font(item.title.isEmpty ? .body : .callout)
                    .foregroundStyle(item.title.isEmpty ? GwydionColor.ink : GwydionColor.muted)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : (hasVisual ? 4 : 10))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: GwydionSpacing.s) {
                switch entry?.completionState {
                case .read?: StatusLabel(Text("Read", bundle: .module), systemImage: "checkmark.circle", tone: .positive)
                case .skipped?: StatusLabel(Text("Skipped", bundle: .module), systemImage: "forward")
                default: EmptyView()
                }
                if model.isSaved(item.id) { StatusLabel(Text("Saved", bundle: .module), systemImage: "bookmark.fill", tone: .positive) }
            }
        }
        // VoiceOver: the post is one element, with the page's actions on it.
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("immersive-summary")
        .accessibilityActions { accessibilityActions(item) }
    }

    @ViewBuilder
    private func accessibilityActions(_ item: FeedItem) -> some View {
        if let entry, entry.completionState == .unread {
            Button(LocalizedStringResource("Mark read", bundle: .module)) { handle(.read, item) }
            Button(LocalizedStringResource("Skip", bundle: .module)) { handle(.skipped, item) }
        } else if entry != nil {
            Button(LocalizedStringResource("Undo", bundle: .module)) { Task { await model.reopenAfterUndo(itemID: item.id) } }
        }
        Button(model.isSaved(item.id) ? LocalizedStringResource("Unsave", bundle: .module) : LocalizedStringResource("Save", bundle: .module)) {
            Task { await model.toggleSaved(item) }
        }
        Button(LocalizedStringResource("Open article", bundle: .module)) { openArticle() }
        if !isHidden(item), !item.imageAttachments.isEmpty {
            Button(LocalizedStringResource("View images", bundle: .module)) {
                openViewer(MediaViewerRequest(images: item.imageAttachments, index: 0))
            }
        }
    }

    private func handle(_ state: EditionEntryState, _ item: FeedItem) {
        Task {
            await model.setState(state, itemID: item.id)
            onHandled()
        }
    }

    private func actions(_ item: FeedItem) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: GwydionSpacing.xs) {
                handlingButtons(item, compact: false)
                Spacer(minLength: GwydionSpacing.xs)
                secondaryButtons(item)
            }
            VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
                HStack(spacing: GwydionSpacing.xs) { handlingButtons(item, compact: false) }
                HStack(spacing: GwydionSpacing.xs) { secondaryButtons(item) }
            }
            VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
                handlingButtons(item, compact: false)
                secondaryButtons(item)
            }
        }
    }

    @ViewBuilder
    private func handlingButtons(_ item: FeedItem, compact: Bool) -> some View {
        if let entry {
            if entry.completionState == .unread {
                Button { handle(.read, item) } label: {
                    Label(LocalizedStringResource("Mark read", bundle: .module), systemImage: "checkmark")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionPrimaryButton()
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("immersive-mark-read")
                Button { handle(.skipped, item) } label: {
                    Label(LocalizedStringResource("Skip", bundle: .module), systemImage: "forward")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .accessibilityIdentifier("immersive-skip")
            } else {
                Button { Task { await model.reopenAfterUndo(itemID: item.id) } } label: {
                    Label(
                        entry.completionState == .read
                            ? LocalizedStringResource("Read · Undo", bundle: .module)
                            : LocalizedStringResource("Skipped · Undo", bundle: .module),
                        systemImage: "arrow.uturn.backward"
                    )
                    .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .accessibilityIdentifier("immersive-undo")
            }
        }
    }

    @ViewBuilder
    private func secondaryButtons(_ item: FeedItem) -> some View {
        let saved = model.isSaved(item.id)
        Button { Task { await model.toggleSaved(item) } } label: {
            Label(
                saved ? LocalizedStringResource("Saved", bundle: .module) : LocalizedStringResource("Save", bundle: .module),
                systemImage: saved ? "bookmark.fill" : "bookmark"
            )
            .labelStyle(.iconOnly)
            .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
        }
        .gwydionSecondaryButton()
        .keyboardShortcut("s", modifiers: .command)
        if let url = item.canonicalURL {
            ShareLink(item: url) {
                Label(LocalizedStringResource("Share", bundle: .module), systemImage: "square.and.arrow.up")
                    .labelStyle(.iconOnly)
                    .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
            }
            .gwydionSecondaryButton()
        }
        Button { openArticle() } label: {
            Label(LocalizedStringResource("Open article", bundle: .module), systemImage: "doc.text")
                .labelStyle(.iconOnly)
                .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
        }
        .gwydionSecondaryButton()
        .accessibilityIdentifier("immersive-open-article")
    }
}

/// The end of the edition. "You're caught up with this edition." once every entry is handled; otherwise it
/// says how many are still unread and offers to go back to the first one. Never offers more to read.
private struct ImmersiveCompletionPage: View {
    let model: AppModel
    let pageIDs: [String]
    let goToFirstUnread: () -> Void
    let done: () -> Void

    var body: some View {
        let entries = model.edition?.visibleEntries.filter { pageIDs.contains($0.itemID) } ?? []
        let unread = entries.filter { $0.completionState == .unread }.count
        let read = entries.filter { $0.completionState == .read }.count
        let skipped = entries.filter { $0.completionState == .skipped }.count
        let saved = entries.filter { model.isSaved($0.itemID) }.count
        ScrollView {
            VStack(spacing: GwydionSpacing.m) {
                Image(systemName: unread == 0 ? "checkmark.seal" : "book.pages")
                    .font(.system(size: 48, weight: .regular))
                    .foregroundStyle(GwydionColor.accent)
                    .accessibilityHidden(true)
                if unread == 0 {
                    Text("You're caught up with this edition.", bundle: .module)
                        .font(.title2.weight(.semibold))
                        .accessibilityIdentifier("immersive-complete")
                } else {
                    Text("End of this edition", bundle: .module)
                        .font(.title2.weight(.semibold))
                        .accessibilityIdentifier("immersive-end")
                    Text("\(unread) items are still unread.", bundle: .module)
                        .font(.body)
                        .foregroundStyle(GwydionColor.muted)
                }
                Text("\(read) read · \(skipped) skipped · \(saved) saved", bundle: .module)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(GwydionColor.muted)
                VStack(spacing: GwydionSpacing.s) {
                    if unread > 0 {
                        Button(action: goToFirstUnread) {
                            Text("Go to first unread", bundle: .module)
                                .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                        }
                        .gwydionSecondaryButton()
                    }
                    Button(action: done) {
                        Text("Done", bundle: .module)
                            .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                    }
                    .gwydionPrimaryButton()
                    .accessibilityIdentifier("immersive-done")
                }
                .frame(maxWidth: 360)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(GwydionColor.ink)
            .padding(GwydionSpacing.xl)
            .frame(maxWidth: GwydionSpacing.readableWidth)
            .frame(maxWidth: .infinity, minHeight: 0)
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background { GwydionBackdrop() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersive-completion")
    }
}
