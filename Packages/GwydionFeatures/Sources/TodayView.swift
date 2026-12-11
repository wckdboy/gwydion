import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Today: a frozen, finite, chronological edition with an explicit end.
struct TodayView: View {
    enum Segment: Hashable { case edition, all, filtered }

    @Bindable var model: AppModel
    var selectTab: (AppTab) -> Void
    @State private var segment: Segment = .edition
    @State private var path: [String] = []
    @State private var selection: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            // iPad / large windows: list and reader side by side (GWYDION.md §4). Arrow keys move the
            // list selection; handled items advance to the next unread entry of the frozen edition.
            NavigationSplitView {
                decorated(content)
                    .navigationSplitViewColumnWidth(min: 340, ideal: 420, max: 520)
            } detail: {
                NavigationStack {
                    if let selection {
                        ReaderView(model: model, itemID: selection, onHandled: { advance(from: selection) })
                            .id(selection)
                    } else {
                        StateMessage(
                            Text("Select an item to read", bundle: .module),
                            message: Text("Your edition stays in order on the left. Nothing new is added while you read.", bundle: .module),
                            systemImage: "doc.text"
                        )
                        .background(GwydionColor.canvas)
                    }
                }
            }
        } else {
            NavigationStack(path: $path) {
                decorated(content)
                    .navigationDestination(for: String.self) { itemID in
                        ReaderView(model: model, itemID: itemID)
                    }
            }
        }
    }

    private func decorated(_ view: some View) -> some View {
        view
            .background(GwydionColor.canvas)
            .navigationTitle(Text("Today", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label(LocalizedStringResource("Refresh", bundle: .module), systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshing || model.sources.isEmpty)
                    .keyboardShortcut("r", modifiers: .command)
                }
            }
            .refreshable { await model.refresh() }
    }

    /// Next unread visible entry after `itemID` in edition order; `nil` at the end (the edition is
    /// finite, so the reader shows the empty detail rather than looping or pulling in new items).
    private func advance(from itemID: String) {
        guard segment == .edition, let entries = model.edition?.visibleEntries,
              let index = entries.firstIndex(where: { $0.itemID == itemID })
        else { return }
        selection = entries[(index + 1)...].first(where: { $0.completionState == .unread })?.itemID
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
                    }
                }
                switch segment {
                case .edition: editionSection
                case .all: allSection
                case .filtered: filteredSection
                }
            }
            .scrollContentBackground(.hidden)
            .readableColumn()
            .animation(nil, value: segment)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            GwydionTypography.wordmark("Gwydion")
            Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                .font(.title3.weight(.semibold))
                .foregroundStyle(GwydionColor.ink)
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
                let attention = model.sourcesNeedingAttention.count
                if attention > 0 {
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
            if let report = model.lastReport, report.isPartialSuccess {
                Text("Some sources failed to refresh. Cached content is shown; healthy sources were updated.", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
        }
        .listRowBackground(Color.clear)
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
            }
            if edition.edition.status == .completed || (edition.isReadyToComplete && !edition.visibleEntries.isEmpty) {
                Section { CompletionView(model: model, edition: edition, segment: $segment, selectTab: selectTab) }
            } else if edition.visibleEntries.isEmpty {
                Section {
                    StateMessage(
                        Text("Nothing new in this edition", bundle: .module),
                        message: Text("No unread items were waiting when this edition was created.", bundle: .module),
                        systemImage: "tray"
                    )
                }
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
        } else {
            Section {
                StateMessage(
                    Text("Begin today's edition", bundle: .module),
                    message: Text("Gwydion freezes what has arrived so far into a finite, chronological edition. New items wait for you to ask.", bundle: .module),
                    systemImage: "book.pages"
                ) {
                    Button(LocalizedStringResource("Begin edition", bundle: .module)) { Task { await model.startNewEdition() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: EditionEntry) -> some View {
        if let item = model.itemsByID[entry.itemID] {
            ItemLink(itemID: item.id, isSplit: sizeClass == .regular, isSelected: selection == item.id) {
                ItemRow(
                    item: item,
                    sourceTitle: model.source(for: item)?.title ?? "",
                    state: entry.completionState,
                    isSaved: model.isSaved(item.id),
                    filterExplanation: entry.filterExplanation
                )
            }
            .accessibilityIdentifier("edition-entry")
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
            }
            ForEach(model.allItems) { item in
                ItemLink(itemID: item.id, isSplit: sizeClass == .regular, isSelected: selection == item.id) {
                    ItemRow(item: item, sourceTitle: model.source(for: item)?.title ?? "", isSaved: model.isSaved(item.id))
                }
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
                    message: Text("Items matching your muted keywords appear here with the reason. Nothing is deleted.", bundle: .module),
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            }
            ForEach(filtered) { entry in
                if let item = model.itemsByID[entry.itemID] {
                    VStack(alignment: .leading) {
                        ItemLink(itemID: item.id, isSplit: sizeClass == .regular, isSelected: selection == item.id) {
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
            if failed > 0 {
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
            Button(LocalizedStringResource("Review filtered", bundle: .module)) { segment = .filtered }.buttonStyle(.bordered)
        }
        Button(LocalizedStringResource("View saved", bundle: .module)) { selectTab(.saved) }.buttonStyle(.bordered)
        Button(LocalizedStringResource("Start another edition", bundle: .module)) { Task { await model.startNewEdition() } }.buttonStyle(.bordered)
    }
}

struct OnboardingView: View {
    let model: AppModel
    var selectTab: (AppTab) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: GwydionSpacing.l) {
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
                    .buttonStyle(.borderedProminent)
                    Button {
                        Task { await model.loadDemo() }
                    } label: {
                        Label(LocalizedStringResource("Explore with demo feeds", bundle: .module), systemImage: "sparkles.rectangle.stack")
                            .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                    }
                    .buttonStyle(.bordered)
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

/// Opens an item: a pushed reader on compact widths, or the list selection (driving the detail
/// column) in the regular-width split view, where value links have no navigation destination.
private struct ItemLink<Label: View>: View {
    let itemID: String
    let isSplit: Bool
    var isSelected = false
    @ViewBuilder var label: Label

    var body: some View {
        if isSplit {
            label.tag(itemID).environment(\.gwydionOnAccent, isSelected)
        } else {
            NavigationLink(value: itemID) { label }
        }
    }
}
