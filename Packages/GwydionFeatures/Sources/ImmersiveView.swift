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

/// Pure layout and navigation rules for immersive mode, kept apart from the views so they can be unit-tested.
enum ImmersiveLayout {
    /// Media no wider than this (width / height) fills the page edge to edge, cropping as needed; wider media fits,
    /// centred on the whole page over a blurred copy of itself. The viewer always shows the whole image.
    static let fillRatioLimit = 1.25

    /// Portrait, square and undeclared images and videos fill the page.
    static func fillsPage(_ visual: Attachment) -> Bool {
        guard visual.kind == .image || visual.kind == .video else { return false }
        return (visual.aspectRatio ?? 0) <= fillRatioLimit
    }

    /// The longest decoded edge, in pixels, any full-screen image may have (memory: a 4096 px RGBA image is 64 MB).
    static let maxDecodePixels: CGFloat = 4096

    /// Longest edge in points to decode `visual` for, on a page of `size`: the area it actually occupies when
    /// filling or fitting, never more than `maxDecodePixels` at `scale`.
    static func decodePointSize(for visual: Attachment, in size: CGSize, fills: Bool, scale: CGFloat) -> CGFloat {
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        let longEdge: CGFloat
        if let ratio = visual.aspectRatio.map({ CGFloat($0) }), ratio > 0 {
            let pageRatio = width / height
            if fills {
                // Covers the page: one side matches, the other overflows.
                longEdge = ratio > pageRatio ? max(height, height * ratio) : max(width, width / ratio)
            } else {
                // Inside the page: one side matches, the other is shorter.
                longEdge = ratio > pageRatio ? max(width, width / ratio) : max(height, height * ratio)
            }
        } else {
            longEdge = max(width, height)
        }
        return cappedPointSize(longEdge, scale: scale)
    }

    /// `points` limited so that `points × scale` stays within `maxDecodePixels`.
    static func cappedPointSize(_ points: CGFloat, scale: CGFloat) -> CGFloat {
        min(points, maxDecodePixels / max(scale, 1))
    }
}

enum ImmersiveNavigation {
    /// The first page after `id` (or from the start) whose entry is unread. Pages whose entry or item has gone
    /// (`state` is `nil`) are skipped, so "Go to first unread" never lands on an "Item unavailable" page.
    static func firstUnread(after id: String?, in pageIDs: [String], state: (String) -> EditionEntryState?) -> String? {
        let start = id.flatMap { pageIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        guard start <= pageIDs.count else { return nil }
        return pageIDs[start...].first { state($0) == .unread }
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
    /// Measured, so pages keep their panel and badges clear of it at every text size.
    @State private var topBarHeight: CGFloat = 52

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
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        // Immersive mode is always dark; this presentation's status bar follows it in the light appearance too.
        .preferredColorScheme(.dark)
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
        // Space the top bar takes: the safe area, its padding, its measured height and a gap.
        let topReserved = insets.top + GwydionSpacing.xs + topBarHeight + GwydionSpacing.s
        return ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(pageIDs, id: \.self) { id in
                    ImmersivePage(
                        model: model,
                        itemID: id,
                        insets: insets,
                        topReserved: topReserved,
                        // Media pauses under the reader sheet and the image viewer, not only off screen.
                        isActive: position == id && reading == nil && viewer == nil,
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

    /// Close on the leading side; the position and up/down share one glass capsule on the trailing side. Up/down
    /// (and ↑/↓) keep the pager usable with Switch Control, Full Keyboard Access and a hardware keyboard.
    private var topBar: some View {
        HStack(spacing: GwydionSpacing.xs) {
            Button { dismiss() } label: {
                Label(LocalizedStringResource("Close", bundle: .module), systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("immersive-close")
            Spacer(minLength: GwydionSpacing.xs)
            GlassEffectContainer {
                HStack(spacing: 0) {
                    stepButton(
                        LocalizedStringResource("Previous item", bundle: .module), systemImage: "chevron.up",
                        disabled: currentIndex == 0, shortcut: .upArrow
                    ) { move(by: -1) }
                    if let pageIndex {
                        Text("\(pageIndex + 1) of \(pageIDs.count)", bundle: .module)
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, GwydionSpacing.xxs)
                            .accessibilityIdentifier("immersive-position")
                    }
                    stepButton(
                        LocalizedStringResource("Next item", bundle: .module), systemImage: "chevron.down",
                        disabled: position == Self.completionID, shortcut: .downArrow
                    ) { move(by: 1) }
                    .accessibilityIdentifier("immersive-next")
                }
                .padding(.horizontal, GwydionSpacing.xxs)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
        }
        // The bar stays compact at the largest text sizes; long-press shows the large content viewer.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func stepButton(
        _ title: LocalizedStringResource,
        systemImage: String,
        disabled: Bool,
        shortcut: KeyEquivalent,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(minWidth: GwydionSpacing.touchTarget, minHeight: GwydionSpacing.touchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: [])
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .accessibilityShowsLargeContentViewer()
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
        ImmersiveNavigation.firstUnread(after: id, in: pageIDs, state: state(of:))
    }

    /// The entry's state, or `nil` when its entry or item is gone (deleted with its source mid-session).
    private func state(of id: String) -> EditionEntryState? {
        guard model.itemsByID[id] != nil else { return nil }
        return model.edition?.entries.first { $0.itemID == id }?.completionState
    }
}

/// One post, full screen. Portrait and square media fill the page edge to edge; wider media is centred on the whole
/// page over a blurred, darkened copy of itself. A compact glass panel at the bottom holds the source, time, title,
/// two lines of summary (tap for more) and Mark read / Skip; Save, Share and Open article sit on a vertical glass rail
/// on the trailing edge, just above the panel. Posts without media, behind a content warning or collapsed by a filter use the graphite backdrop
/// and show more of their text.
private struct ImmersivePage: View {
    let model: AppModel
    let itemID: String
    let insets: EdgeInsets
    /// Height at the top kept clear for the top bar.
    let topReserved: CGFloat
    let isActive: Bool
    let onHandled: () -> Void
    let openViewer: (MediaViewerRequest) -> Void
    let openArticle: () -> Void
    @State private var revealed = false
    @State private var expanded = false
    @State private var panelHeight: CGFloat = 0
    @State private var actionsHeight: CGFloat = 0
    @State private var railHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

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
            let size = proxy.size
            let visual = visual(item)
            let fills = visual.map(ImmersiveLayout.fillsPage) ?? false
            // The panel may grow up to the top bar, never under it.
            // The gallery badge sits just under the top bar; keep the rail and panel clear of it too.
            let badgeReserve: CGFloat = hasGalleryBadge(item, visual: visual) ? 36 : 0
            let panelLimit = max(200, size.height - topReserved - badgeReserve - insets.bottom - GwydionSpacing.m)
            ZStack(alignment: .bottom) {
                backdrop(visual, size: size, fills: fills)
                if let visual {
                    foreground(visual, item: item, size: size, fills: fills)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                    // Scrim: keeps the panel legible on bright images, under the panel only.
                    LinearGradient(colors: [.clear, .black.opacity(0.5), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(size.height, panelHeight + insets.bottom + 120))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // The rail sits on the trailing edge just above the panel, so the panel keeps the full width for
                // Mark read and Skip side by side.
                VStack(alignment: .trailing, spacing: GwydionSpacing.s) {
                    rail(item)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { railHeight = $0 }
                    panel(item, hasVisual: visual != nil, limit: panelLimit - railHeight - GwydionSpacing.s)
                        .frame(maxWidth: GwydionSpacing.readableWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                }
                .padding(.horizontal, GwydionSpacing.m)
                .padding(.bottom, insets.bottom + GwydionSpacing.m)
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topTrailing) { galleryBadge(item, visual: visual) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersive-page")
    }

    // MARK: Media

    /// Behind fitted media: a blurred, darkened copy of the same picture covering the whole page, so the page always
    /// reads as full screen. Filled media covers the page itself.
    @ViewBuilder
    private func backdrop(_ visual: Attachment?, size: CGSize, fills: Bool) -> some View {
        let image = visual.flatMap { $0.kind == .image ? $0 : $0.posterImage }
        if let image, !fills, size.height > 0 {
            RemoteImage(attachment: image, maxPointSize: 240, contentMode: .fill, usesPreview: true, placeholderRatio: size.width / size.height)
                .frame(width: size.width, height: size.height)
                .blur(radius: 24)
                .overlay(Color.black.opacity(0.25))
                .clipped()
                .accessibilityHidden(true)
        } else if visual != nil {
            Color.black
        } else {
            GwydionBackdrop()
        }
    }

    @ViewBuilder
    private func foreground(_ visual: Attachment, item: FeedItem, size: CGSize, fills: Bool) -> some View {
        let decodeSize = ImmersiveLayout.decodePointSize(for: visual, in: size, fills: fills, scale: displayScale)
        if visual.kind == .video {
            PlayableMedia(
                attachment: visual,
                maxPointSize: decodeSize,
                fillsContainer: true,
                cropsToFill: fills,
                isActive: isActive,
                originalURL: item.canonicalURL
            )
        } else {
            let images = item.imageAttachments
            Button {
                openViewer(MediaViewerRequest(images: images, index: images.firstIndex(of: visual) ?? 0))
            } label: {
                RemoteImage(
                    attachment: visual,
                    maxPointSize: decodeSize,
                    contentMode: fills ? .fill : .fit,
                    usesPreview: false,
                    placeholderRatio: fills && size.height > 0 ? size.width / size.height : visual.aspectRatio.map { CGFloat($0) },
                    adoptsImageRatio: !fills
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the image full screen", bundle: .module))
            .accessibilityIdentifier("immersive-image")
        }
    }

    private func hasGalleryBadge(_ item: FeedItem, visual: Attachment?) -> Bool {
        visual?.kind == .image && item.imageAttachments.count > 1
    }

    @ViewBuilder
    private func galleryBadge(_ item: FeedItem, visual: Attachment?) -> some View {
        let count = item.imageAttachments.count
        if hasGalleryBadge(item, visual: visual) {
            Label { Text(verbatim: "\(count)") } icon: { Image(systemName: "square.stack") }
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, GwydionSpacing.xs)
                .padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                // Decorative (VoiceOver has "View images"): kept small so it never grows into the rail.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(.trailing, GwydionSpacing.m)
                .padding(.top, topReserved)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Panel

    private func panel(_ item: FeedItem, hasVisual: Bool, limit: CGFloat) -> some View {
        let source = model.source(for: item)?.title ?? ""
        let spacing = GwydionSpacing.s
        // What the text may take: the panel's limit minus its padding, the actions and the gaps between them.
        let textLimit = max(64, limit - GwydionSpacing.m * 2 - actionsHeight - spacing * 2)
        return VStack(alignment: .leading, spacing: spacing) {
            ScrollView {
                summary(item, source: source, hasVisual: hasVisual)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: textLimit)
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: spacing) {
                if isHidden(item) {
                    Button { revealed = true } label: {
                        Text(item.contentWarning != nil ? "Show content" : "Show", bundle: .module)
                            .frame(minHeight: GwydionSpacing.touchTarget)
                    }
                    .gwydionSecondaryButton()
                    .accessibilityIdentifier("immersive-reveal")
                }
                handlingButtons(item)
            }
            // Large enough to read, small enough to leave the post's text room on a small phone; a long press shows
            // the large content viewer.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityShowsLargeContentViewer()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
        }
        .padding(GwydionSpacing.m)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: GwydionSpacing.cardRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersive-panel")
    }

    private func summary(_ item: FeedItem, source: String, hasVisual: Bool) -> some View {
        let showsSummary = !isHidden(item) && !item.summary.isEmpty && item.summary != item.title
        return VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            if dynamicTypeSize.isAccessibilitySize {
                // Stacked at the largest sizes, so neither the source nor the time is squeezed.
                Text(verbatim: source)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
            } else {
                HStack(spacing: GwydionSpacing.xs) {
                    SourceGlyph(title: source)
                    Text(verbatim: source)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(GwydionColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: GwydionSpacing.xs)
                    Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
                }
            }
            if expanded {
                if let author = item.author {
                    Text(verbatim: author)
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }
                if let attribution = item.attribution {
                    Label { Text(verbatim: attribution) } icon: { Image(systemName: "arrow.2.squarepath") }
                        .font(.caption)
                        .foregroundStyle(GwydionColor.muted)
                }
            }
            if let warning = item.contentWarning {
                StatusLabel(Text(verbatim: warning), systemImage: "exclamationmark.bubble", tone: .caution)
            }
            if let reason = entry?.filterExplanation {
                StatusLabel(ItemRow.reasonText(reason), systemImage: "line.3.horizontal.decrease.circle", tone: .caution)
            }
            if !item.title.isEmpty {
                Text(verbatim: item.title)
                    .font(hasVisual ? .headline : .title2.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                    .lineLimit(expanded ? nil : (hasVisual ? 3 : 6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsSummary {
                Text(verbatim: item.summary)
                    .font(item.title.isEmpty ? .body : .callout)
                    .foregroundStyle(item.title.isEmpty ? GwydionColor.ink : GwydionColor.muted)
                    .lineLimit(expanded ? nil : (hasVisual ? 2 : 8))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
        // Tap the text for the whole summary, again for the short version.
        .onTapGesture { expanded.toggle() }
        // VoiceOver: the post is one element (it reads the whole text), with the page's actions on it.
        .accessibilityElement(children: .combine)
        .accessibilityValue(statusText(item))
        .accessibilityIdentifier("immersive-summary")
        .accessibilityActions { accessibilityActions(item) }
    }

    /// "Read", "Skipped", "Saved" for VoiceOver; the buttons show the same visually.
    private func statusText(_ item: FeedItem) -> Text {
        var parts: [String] = []
        switch entry?.completionState {
        case .read?: parts.append(String(localized: "Read", bundle: .module))
        case .skipped?: parts.append(String(localized: "Skipped", bundle: .module))
        default: break
        }
        if model.isSaved(item.id) { parts.append(String(localized: "Saved", bundle: .module)) }
        return Text(verbatim: parts.joined(separator: ", "))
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
        if !item.summary.isEmpty {
            Button(expanded ? LocalizedStringResource("Show less", bundle: .module) : LocalizedStringResource("Show more", bundle: .module)) {
                expanded.toggle()
            }
        }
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

    /// Mark read and Skip in one row (stacked only when the text is too large to fit), or Undo once handled.
    /// Keyboard shortcuts apply to the page on screen only: neighbouring pages stay alive in the pager.
    @ViewBuilder
    private func handlingButtons(_ item: FeedItem) -> some View {
        if let entry {
            if entry.completionState == .unread {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: GwydionSpacing.xs) { markReadButton(item); skipButton(item) }
                    VStack(alignment: .leading, spacing: GwydionSpacing.xs) { markReadButton(item); skipButton(item) }
                }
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

    private func markReadButton(_ item: FeedItem) -> some View {
        Button { handle(.read, item) } label: {
            Label(LocalizedStringResource("Mark read", bundle: .module), systemImage: "checkmark")
                .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
        }
        .gwydionPrimaryButton()
        .keyboardShortcut(isActive ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .accessibilityIdentifier("immersive-mark-read")
    }

    private func skipButton(_ item: FeedItem) -> some View {
        Button { handle(.skipped, item) } label: {
            Label(LocalizedStringResource("Skip", bundle: .module), systemImage: "forward")
                .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
        }
        .gwydionSecondaryButton()
        .keyboardShortcut(isActive ? KeyboardShortcut(.rightArrow, modifiers: .command) : nil)
        .accessibilityIdentifier("immersive-skip")
    }

    // MARK: Rail

    /// Save, Share and Open article as round glass buttons on the trailing edge, as in vertical-video apps.
    private func rail(_ item: FeedItem) -> some View {
        let saved = model.isSaved(item.id)
        return GlassEffectContainer {
            VStack(spacing: GwydionSpacing.s) {
                Button { Task { await model.toggleSaved(item) } } label: {
                    railLabel(saved ? LocalizedStringResource("Saved", bundle: .module) : LocalizedStringResource("Save", bundle: .module),
                              systemImage: saved ? "bookmark.fill" : "bookmark")
                }
                .railButton()
                .keyboardShortcut(isActive ? KeyboardShortcut("s", modifiers: .command) : nil)
                .accessibilityIdentifier("immersive-save")
                if let url = item.canonicalURL {
                    ShareLink(item: url) {
                        railLabel(LocalizedStringResource("Share", bundle: .module), systemImage: "square.and.arrow.up")
                    }
                    .railButton()
                    .accessibilityIdentifier("immersive-share")
                }
                Button { openArticle() } label: {
                    railLabel(LocalizedStringResource("Open article", bundle: .module), systemImage: "doc.text")
                }
                .railButton()
                .accessibilityIdentifier("immersive-open-article")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func railLabel(_ title: LocalizedStringResource, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.title3)
            // A square content box, so every circle on the rail is the same size whatever the symbol's width.
            .frame(width: 28, height: 28)
    }
}

private extension View {
    func railButton() -> some View {
        buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .foregroundStyle(GwydionColor.ink)
            .accessibilityShowsLargeContentViewer()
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
        // Entries whose item is gone (deleted with its source mid-session) are not counted, matching
        // "Go to first unread", which skips them.
        let entries = model.edition?.visibleEntries.filter { pageIDs.contains($0.itemID) && model.itemsByID[$0.itemID] != nil } ?? []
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
