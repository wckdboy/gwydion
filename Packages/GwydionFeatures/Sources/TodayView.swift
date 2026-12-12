import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Today: a frozen, finite, chronological edition with an explicit end.
struct TodayView: View {
    enum Segment: Hashable { case edition, all, filtered }

    @Bindable var model: AppModel
    var selectTab: (AppTab) -> Void
    /// An item to open, from the edition strip's Continue: pushed on iPhone, selected in the split view.
    @Binding var openRequest: String?
    @State private var segment: Segment = .edition
    @State private var path: [String] = []
    @State private var selection: String?
    /// The item a pushed (compact) reader has paged to, so a size-class change keeps the page on screen.
    @State private var pagedTo: String?
    /// Collapsed entries the reader chose to show in full (this screen only; the edition is unchanged).
    @State private var expanded: Set<String> = []
    /// Immersive full-screen mode over the frozen edition (issue #44).
    @State private var immersive: ImmersiveSession?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        layout
            .onChange(of: openRequest, initial: true) { _, itemID in
                guard let itemID else { return }
                segment = .edition
                if sizeClass == .regular {
                    selection = itemID
                } else {
                    path = [itemID]
                }
                openRequest = nil
            }
            .immersiveEdition($immersive, model: model)
            .syncsOpenItem(sizeClass: sizeClass, selection: $selection, path: $path, pagedTo: $pagedTo)
            .onChange(of: path) { _, _ in pagedTo = nil }
    }

    @ViewBuilder
    private var layout: some View {
        // First run (no sources) is a single full-width page on iPad too: there is nothing to select yet, so no
        // reader column with a "Select an item" message beside the onboarding.
        if sizeClass == .regular, !model.sources.isEmpty {
            // iPad / large windows: list and reader side by side (GWYDION.md §4). Arrow keys move the
            // list selection; handled items advance to the next unread entry of the frozen edition.
            ListDetailLayout {
                decorated(content)
            } detail: {
                if let selection {
                    let _ = PerformanceSignposts.beginReaderOpen()
                    // Paging keeps the list selection in step; read/skip moves to the next unread item.
                    ReaderView(model: model, itemID: selection, pageIDs: pageIDs, onPageChange: { self.selection = $0 })
                } else {
                    SplitDetailPlaceholder(
                        title: Text("Select an item to read", bundle: .module),
                        message: Text("Your edition stays in order on the left. Nothing new is added while you read.", bundle: .module),
                        systemImage: "doc.text"
                    )
                }
            }
        } else {
            NavigationStack(path: $path) {
                decorated(content)
                    .navigationDestination(for: String.self) { itemID in
                        let _ = PerformanceSignposts.beginReaderOpen()
                        ReaderView(model: model, itemID: itemID, pageIDs: pageIDs, onPageChange: { pagedTo = $0 })
                    }
            }
        }
    }

    private func decorated(_ view: some View) -> some View {
        view
            .gwydionBackdrop()
            .navigationTitle(Text("Today", bundle: .module))
            .navigationSubtitle(Text(verbatim: subtitle))
            .toolbar {
                if segment == .edition, model.edition != nil {
                    ToolbarItem(placement: .primaryAction) { ImmersiveButton(model: model, session: $immersive) }
                }
                // Layout and Refresh share one glass capsule. Not during onboarding: with no sources there is
                // nothing to lay out or refresh, and the first-run actions should stand alone.
                if !model.sources.isEmpty {
                    ToolbarItemGroup(placement: .primaryAction) {
                        @Bindable var preferences = model.preferences
                        Picker(selection: $preferences.editionLayout) {
                            Label(LocalizedStringResource("Cards", bundle: .module), systemImage: "rectangle.grid.1x2").tag(EditionLayout.cards)
                            Label(LocalizedStringResource("List", bundle: .module), systemImage: "list.bullet").tag(EditionLayout.list)
                        } label: {
                            Label(LocalizedStringResource("Layout", bundle: .module), systemImage: usesCards ? "rectangle.grid.1x2" : "list.bullet")
                        }
                        .pickerStyle(.menu)
                        Button {
                            Task { await model.refresh() }
                        } label: {
                            Label(LocalizedStringResource("Refresh", bundle: .module), systemImage: "arrow.clockwise")
                        }
                        .disabled(model.isRefreshing)
                        .keyboardShortcut("r", modifiers: .command)
                    }
                }
            }
            .refreshable { await model.refresh() }
    }

    /// "Saturday 12 December": the edition's date (today's before one starts), plus "Edition complete" when done.
    /// The count of what is left lives in the header's progress only, so it is not repeated here. At accessibility
    /// text sizes the date is abbreviated ("Sat 12 Dec") so the one-line subtitle is not cut off mid-word.
    private var subtitle: String {
        let created = model.edition?.edition.createdAt ?? .now
        let date = dynamicTypeSize.isAccessibilitySize
            ? created.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            : created.formatted(.dateTime.weekday(.wide).day().month(.wide))
        guard let edition = model.edition, !model.sources.isEmpty, edition.edition.status == .completed else { return date }
        return date + " · " + String(localized: "Edition complete", bundle: .module)
    }

    private var usesCards: Bool { model.preferences.editionLayout == .cards }

    /// Items the reader pages through: the frozen edition, everything cached, or the filtered items, in list
    /// order. Never more than what the current list shows.
    private var pageIDs: [String] {
        switch segment {
        case .edition: model.edition?.visibleEntries.map(\.itemID) ?? []
        case .all: model.allItems.map(\.id)
        case .filtered: model.edition?.filteredEntries.map(\.itemID) ?? []
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.sources.isEmpty {
            OnboardingView(model: model, selectTab: selectTab)
        } else {
            List(selection: sizeClass == .regular ? $selection : nil) {
                Section {
                    header
                }
                if model.edition != nil {
                    Section {
                        Picker(LocalizedStringResource("View", bundle: .module), selection: $segment) {
                            Text("Edition", bundle: .module).tag(Segment.edition)
                            Text("All", bundle: .module).tag(Segment.all)
                            Text("Filtered", bundle: .module).tag(Segment.filtered)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                switch segment {
                case .edition: editionSection
                case .all: allSection
                case .filtered: filteredSection
                }
            }
            .scrollContentBackground(.hidden)
            .glassScrollEdges()
            .cardRowSpacing()
            .readableColumn()
            .animation(nil, value: segment)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            // The date and what is left now sit in the navigation subtitle; the header keeps the mark,
            // refresh status and the edition's progress.
            HStack(spacing: GwydionSpacing.xs) {
                GwydionMarkTile(size: 24)
                GwydionTypography.wordmark("Gwydion")
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: GwydionSpacing.s) {
                if model.isRefreshing {
                    StatusLabel(Text("Refreshing…", bundle: .module), systemImage: "arrow.triangle.2.circlepath")
                } else if let last = model.lastSuccessfulRefresh {
                    StatusLabel(
                        Text("Updated \(last.formatted(.relative(presentation: .named)))", bundle: .module),
                        systemImage: "checkmark.circle"
                    )
                } else {
                    StatusLabel(Text("Not refreshed yet", bundle: .module), systemImage: "clock", tone: .caution)
                }
                // One message for refresh trouble, as on Sources: the offline / could-not-refresh notice below
                // replaces the count while it shows.
                let attention = model.sourcesNeedingAttention.count
                if attention > 0, model.refreshNotice == nil {
                    StatusLabel(
                        Text("\(attention) sources need attention", bundle: .module),
                        systemImage: "exclamationmark.triangle",
                        tone: .caution
                    )
                }
            }
            if let edition = model.edition {
                EditionProgress(handled: edition.handledVisibleCount, total: edition.visibleEntries.count)
            }
            if let report = model.lastReport, report.isPartialSuccess, model.refreshNotice == nil {
                Text("Some sources failed to refresh. Cached content is shown; healthy sources were updated.", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
            RefreshFailureNotice(model: model)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: Edition

    @ViewBuilder
    private var editionSection: some View {
        if let edition = model.edition {
            if model.newArrivals > 0 {
                Section {
                    Button {
                        Task { await model.startNewEdition() }
                    } label: {
                        Label(
                            LocalizedStringResource("\(model.newArrivals) new items arrived. Start a new edition", bundle: .module),
                            systemImage: "tray.and.arrow.down"
                        )
                    }
                    .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .glassRows()
            }
            if edition.edition.status == .completed || (edition.isReadyToComplete && !edition.visibleEntries.isEmpty) {
                Section { CompletionView(model: model, edition: edition, segment: $segment, selectTab: selectTab) }
                    .glassRows()
            } else if edition.visibleEntries.isEmpty {
                Section {
                    StateMessage(
                        Text("Nothing new in this edition", bundle: .module),
                        message: Text("No unread items were waiting when this edition was created.", bundle: .module),
                        systemImage: "tray"
                    )
                }
                .glassRows()
            }
            Section {
                ForEach(edition.visibleEntries) { entry in
                    entryRow(entry)
                }
            } footer: {
                if edition.edition.omittedCount > 0 {
                    Text("\(edition.edition.omittedCount) older items were left out by your edition budget. They remain in All.", bundle: .module)
                }
            }
        } else if model.allItems.isEmpty {
            // Nothing cached yet: the first fetch is still running, or the sources have delivered nothing.
            Section {
                if model.isRefreshing {
                    StateMessage(
                        Text("Fetching your sources…", bundle: .module),
                        message: Text("The first articles are on their way. Your edition can begin once they arrive.", bundle: .module),
                        systemImage: "arrow.triangle.2.circlepath"
                    ) {
                        ProgressView()
                    }
                } else {
                    StateMessage(
                        Text("No items yet", bundle: .module),
                        message: Text("Your sources have not delivered any articles yet. Refresh to check again.", bundle: .module),
                        systemImage: "tray"
                    ) {
                        // The header's notice already offers Try again; one retry button per screen.
                        if model.refreshNotice == nil {
                            Button(LocalizedStringResource("Refresh", bundle: .module)) { Task { await model.refresh() } }
                                .gwydionSecondaryButton()
                        }
                    }
                }
            }
            .glassRows()
        } else {
            Section {
                StateMessage(
                    Text("Begin today's edition", bundle: .module),
                    message: Text("Gwydion freezes what has arrived so far into a finite, chronological edition. New items wait for you to ask.", bundle: .module),
                    systemImage: "book.pages"
                ) {
                    Button(LocalizedStringResource("Begin edition", bundle: .module)) { Task { await model.startNewEdition() } }
                        .gwydionPrimaryButton()
                }
            }
            .glassRows()
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: EditionEntry) -> some View {
        if let item = model.itemsByID[entry.itemID] {
            Group {
                if entry.filterAction == .collapse, !expanded.contains(entry.itemID) {
                    CollapsedEntryRow(
                        item: item,
                        sourceTitle: model.source(for: item)?.title ?? "",
                        state: entry.completionState,
                        reason: entry.filterExplanation,
                        isCard: usesCards
                    ) {
                        expanded.insert(entry.itemID)
                    }
                } else {
                    SelectableLink(value: item.id, isSplit: sizeClass == .regular, isSelected: selection == item.id, isCard: usesCards) {
                        ItemRow(
                            item: item,
                            sourceTitle: model.source(for: item)?.title ?? "",
                            state: entry.completionState,
                            isSaved: model.isSaved(item.id),
                            filterExplanation: entry.filterExplanation,
                            style: usesCards ? .card : .row
                        )
                    }
                    .accessibilityIdentifier("edition-entry")
                }
            }
            .swipeActions(edge: .leading) {
                if entry.completionState == .unread {
                    Button { Task { await model.setState(.read, itemID: item.id) } } label: {
                        Label(LocalizedStringResource("Read", bundle: .module), systemImage: "checkmark")
                    }
                    .tint(GwydionColor.accent)
                } else {
                    Button { Task { await model.reopenAfterUndo(itemID: item.id) } } label: {
                        Label(LocalizedStringResource("Undo", bundle: .module), systemImage: "arrow.uturn.backward")
                    }
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if entry.completionState == .unread {
                    Button { Task { await model.setState(.skipped, itemID: item.id) } } label: {
                        Label(LocalizedStringResource("Skip", bundle: .module), systemImage: "forward")
                    }
                    .accessibilityIdentifier("row-skip")
                }
                Button { Task { await model.toggleSaved(item) } } label: {
                    Label(saveTitle(isSaved: model.isSaved(item.id)), systemImage: "bookmark")
                }
            }
            .contextMenu {
                Button(LocalizedStringResource("Mark read", bundle: .module), systemImage: "checkmark") { Task { await model.setState(.read, itemID: item.id) } }
                Button(LocalizedStringResource("Skip", bundle: .module), systemImage: "forward") { Task { await model.setState(.skipped, itemID: item.id) } }
                Button(LocalizedStringResource("Mark unread", bundle: .module), systemImage: "arrow.uturn.backward") { Task { await model.reopenAfterUndo(itemID: item.id) } }
                Button(saveTitle(isSaved: model.isSaved(item.id)), systemImage: "bookmark") { Task { await model.toggleSaved(item) } }
                if entry.filterAction == .collapse {
                    if expanded.contains(entry.itemID) {
                        Button(LocalizedStringResource("Collapse again", bundle: .module), systemImage: "rectangle.compress.vertical") { expanded.remove(entry.itemID) }
                    } else {
                        Button(LocalizedStringResource("Show", bundle: .module), systemImage: "eye") { expanded.insert(entry.itemID) }
                    }
                }
                Divider()
                MuteMenuItems(model: model, item: item)
            } preview: {
                ItemPreview(
                    item: item,
                    sourceTitle: model.source(for: item)?.title ?? "",
                    collapsedReason: entry.filterExplanation,
                    isCollapsed: entry.filterAction == .collapse && !expanded.contains(entry.itemID)
                )
            }
        }
    }

    private func saveTitle(isSaved: Bool) -> LocalizedStringResource {
        isSaved ? LocalizedStringResource("Unsave", bundle: .module) : LocalizedStringResource("Save", bundle: .module)
    }

    // MARK: All / Filtered

    @ViewBuilder
    private var allSection: some View {
        Section {
            if model.allItems.isEmpty {
                StateMessage(
                    Text("No items yet", bundle: .module),
                    message: Text("Refresh to fetch your sources.", bundle: .module),
                    systemImage: "tray"
                )
                .listRowBackground(GlassRowBackground())
            }
            ForEach(model.allItems) { item in
                SelectableLink(value: item.id, isSplit: sizeClass == .regular, isSelected: selection == item.id, isCard: usesCards) {
                    ItemRow(
                        item: item,
                        sourceTitle: model.source(for: item)?.title ?? "",
                        isSaved: model.isSaved(item.id),
                        style: usesCards ? .card : .row
                    )
                }
                .contextMenu { MuteMenuItems(model: model, item: item) }
            }
        } footer: {
            Text("Every cached item, newest first. Showing up to 500.", bundle: .module)
        }
    }

    @ViewBuilder
    private var filteredSection: some View {
        let filtered = model.edition?.filteredEntries ?? []
        Section {
            if filtered.isEmpty {
                StateMessage(
                    Text("Nothing filtered", bundle: .module),
                    message: Text("Items your filters move to Filtered appear here with the reason. Nothing is deleted.", bundle: .module),
                    systemImage: "line.3.horizontal.decrease.circle"
                )
                .listRowBackground(GlassRowBackground())
            }
            ForEach(filtered) { entry in
                if let item = model.itemsByID[entry.itemID] {
                    VStack(alignment: .leading) {
                        SelectableLink(value: item.id, isSplit: sizeClass == .regular, isSelected: selection == item.id) {
                            ItemRow(
                                item: item,
                                sourceTitle: model.source(for: item)?.title ?? "",
                                filterExplanation: entry.filterExplanation
                            )
                        }
                        Button(LocalizedStringResource("Show in edition", bundle: .module)) { Task { await model.restoreFiltered(itemID: item.id) } }
                            .font(.footnote)
                            .frame(minHeight: GwydionSpacing.touchTarget)
                    }
                    .listRowBackground(GlassRowBackground(isSelected: sizeClass == .regular && selection == item.id))
                }
            }
        }
    }
}

/// "You're caught up with this edition." No streaks, rewards or automatic next feed.
struct CompletionView: View {
    let model: AppModel
    let edition: EditionSnapshot
    @Binding var segment: TodayView.Segment
    var selectTab: (AppTab) -> Void

    var body: some View {
        let entries = edition.visibleEntries
        let read = entries.filter { $0.completionState == .read }.count
        let skipped = entries.filter { $0.completionState == .skipped }.count
        let saved = edition.entries.filter { model.isSaved($0.itemID) }.count
        let failed = model.sourcesNeedingAttention.count
        VStack(alignment: .leading, spacing: GwydionSpacing.s) {
            Label(LocalizedStringResource("You're caught up with this edition.", bundle: .module), systemImage: "checkmark.seal")
                .accessibilityIdentifier("edition-complete")
                .font(.title3.weight(.semibold))
                .foregroundStyle(GwydionColor.ink)
            Text("\(read) read · \(skipped) skipped · \(saved) saved", bundle: .module)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(GwydionColor.muted)
            if failed > 0, model.refreshNotice == nil {
                StatusLabel(
                    Text("\(failed) sources could not be refreshed", bundle: .module),
                    systemImage: "exclamationmark.triangle",
                    tone: .caution
                )
            }
            ViewThatFits {
                HStack { actions }
                VStack(alignment: .leading) { actions }
            }
        }
        .padding(.vertical, GwydionSpacing.xs)
    }

    @ViewBuilder
    private var actions: some View {
        if !edition.filteredEntries.isEmpty {
            Button(LocalizedStringResource("Review filtered", bundle: .module)) { segment = .filtered }.gwydionSecondaryButton()
        }
        Button(LocalizedStringResource("View saved", bundle: .module)) { selectTab(.saved) }.gwydionSecondaryButton()
        Button(LocalizedStringResource("Start another edition", bundle: .module)) { Task { await model.startNewEdition() } }.gwydionSecondaryButton()
    }
}

struct OnboardingView: View {
    let model: AppModel
    var selectTab: (AppTab) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: GwydionSpacing.l) {
                GwydionMark(size: 168)
                    .frame(maxWidth: .infinity)
                    .padding(.top, GwydionSpacing.m)
                GwydionTypography.wordmark("Gwydion")
                Text("The world, distilled.", bundle: .module)
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                Text("Follow RSS, Atom and JSON feeds in a calm, chronological edition that ends. Everything stays on this device. No account required.", bundle: .module)
                    .foregroundStyle(GwydionColor.muted)
                VStack(alignment: .leading, spacing: GwydionSpacing.s) {
                    Button {
                        selectTab(.sources)
                    } label: {
                        Label(LocalizedStringResource("Add a feed or import OPML", bundle: .module), systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                    }
                    .gwydionPrimaryButton()
                    Button {
                        Task { await model.loadDemo() }
                    } label: {
                        Label(LocalizedStringResource("Explore with demo feeds", bundle: .module), systemImage: "sparkles.rectangle.stack")
                            .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                    }
                    .gwydionSecondaryButton()
                    Text("Demo feeds contain synthetic articles and make no network requests.", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }
            }
            .padding(GwydionSpacing.l)
            .frame(maxWidth: GwydionSpacing.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// "Mute source" and "Mute author" for an item's menus. Muting changes the rules for the next edition;
/// the active edition stays as it is (frozen snapshot), and a short confirmation says so.
struct MuteMenuItems: View {
    let model: AppModel
    let item: FeedItem

    var body: some View {
        Button(LocalizedStringResource("Mute source", bundle: .module), systemImage: "speaker.slash") {
            model.muteSource(id: item.sourceID)
        }
        if let author = item.author, !author.trimmingCharacters(in: .whitespaces).isEmpty {
            Button(LocalizedStringResource("Mute author", bundle: .module), systemImage: "person.crop.circle.badge.xmark") {
                model.muteAuthor(of: item)
            }
        }
    }
}

/// A collapsed edition entry (filter action "Collapse"): source, title and reason on a compact row or card,
/// with Show to expand it in place. It still counts in the edition and can be read or skipped as usual.
struct CollapsedEntryRow: View {
    let item: FeedItem
    let sourceTitle: String
    let state: EditionEntryState
    let reason: String?
    let isCard: Bool
    let show: () -> Void

    var body: some View {
        if isCard {
            content
                .glassCard(padding: GwydionSpacing.s)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
        } else {
            content
                .padding(.vertical, GwydionSpacing.xxs)
                .listRowBackground(GlassRowBackground())
        }
    }

    private var headline: String {
        item.title.isEmpty ? String(item.summary.prefix(140)) : item.title
    }

    private var content: some View {
        HStack(alignment: .center, spacing: GwydionSpacing.s) {
            VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                HStack(spacing: GwydionSpacing.xs) {
                    SourceGlyph(title: sourceTitle)
                    Text(verbatim: sourceTitle)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(GwydionColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: GwydionSpacing.xs)
                    Timestamp(date: item.publishedAt, isFallback: item.publishedAtFallback)
                }
                if item.contentWarning == nil {
                    Text(verbatim: headline)
                        .font(.subheadline)
                        .foregroundStyle(GwydionColor.muted)
                        .lineLimit(1)
                }
                HStack(spacing: GwydionSpacing.s) {
                    if let reason {
                        StatusLabel(ItemRow.reasonText(reason), systemImage: "rectangle.compress.vertical", tone: .caution)
                    }
                    switch state {
                    case .read: StatusLabel(Text("Read", bundle: .module), systemImage: "checkmark.circle", tone: .positive)
                    case .skipped: StatusLabel(Text("Skipped", bundle: .module), systemImage: "forward")
                    case .unread: EmptyView()
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Collapsed by a filter", bundle: .module))
            .accessibilityIdentifier("edition-entry")
            Button(action: show) {
                Text("Show", bundle: .module)
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: GwydionSpacing.touchTarget, minHeight: GwydionSpacing.touchTarget)
            }
            .gwydionSecondaryButton()
            .accessibilityIdentifier("collapsed-show")
        }
    }
}
