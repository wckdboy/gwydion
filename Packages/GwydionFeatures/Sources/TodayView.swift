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

    var body: some View {
        NavigationStack(path: $path) {
            content
                .background(GwydionColor.canvas)
                .navigationTitle("Today")
                .navigationDestination(for: String.self) { itemID in
                    ReaderView(model: model, itemID: itemID)
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await model.refresh() }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .disabled(model.isRefreshing || model.sources.isEmpty)
                        .keyboardShortcut("r", modifiers: .command)
                    }
                }
                .refreshable { await model.refresh() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.sources.isEmpty {
            OnboardingView(model: model, selectTab: selectTab)
        } else {
            List {
                Section {
                    header
                }
                if model.edition != nil {
                    Section {
                        Picker("View", selection: $segment) {
                            Text("Edition").tag(Segment.edition)
                            Text("All").tag(Segment.all)
                            Text("Filtered").tag(Segment.filtered)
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
                    StatusLabel("Refreshing…", systemImage: "arrow.triangle.2.circlepath")
                } else if let last = model.lastSuccessfulRefresh {
                    StatusLabel(
                        String(localized: "Updated \(last.formatted(.relative(presentation: .named)))"),
                        systemImage: "checkmark.circle"
                    )
                } else {
                    StatusLabel("Not refreshed yet", systemImage: "clock", tone: .caution)
                }
                let attention = model.sourcesNeedingAttention.count
                if attention > 0 {
                    StatusLabel(
                        String(localized: "\(attention) sources need attention"),
                        systemImage: "exclamationmark.triangle",
                        tone: .caution
                    )
                }
            }
            if let edition = model.edition {
                EditionProgress(handled: edition.handledVisibleCount, total: edition.visibleEntries.count)
            }
            if let report = model.lastReport, report.isPartialSuccess {
                Text("Some sources failed to refresh. Cached content is shown; healthy sources were updated.")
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
                            String(localized: "\(model.newArrivals) new items arrived. Start a new edition"),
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
                        "Nothing new in this edition",
                        message: "No unread items were waiting when this edition was created.",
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
                    Text("\(edition.edition.omittedCount) older items were left out by your edition budget. They remain in All.")
                }
            }
        } else {
            Section {
                StateMessage(
                    "Begin today's edition",
                    message: "Gwydion freezes what has arrived so far into a finite, chronological edition. New items wait for you to ask.",
                    systemImage: "book.pages"
                ) {
                    Button("Begin edition") { Task { await model.startNewEdition() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: EditionEntry) -> some View {
        if let item = model.itemsByID[entry.itemID] {
            NavigationLink(value: item.id) {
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
                        Label("Read", systemImage: "checkmark")
                    }
                    .tint(GwydionColor.accent)
                } else {
                    Button { Task { await model.reopenAfterUndo(itemID: item.id) } } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if entry.completionState == .unread {
                    Button { Task { await model.setState(.skipped, itemID: item.id) } } label: {
                        Label("Skip", systemImage: "forward")
                    }
                }
                Button { Task { await model.toggleSaved(item) } } label: {
                    Label(model.isSaved(item.id) ? "Unsave" : "Save", systemImage: "bookmark")
                }
            }
            .contextMenu {
                Button("Mark read", systemImage: "checkmark") { Task { await model.setState(.read, itemID: item.id) } }
                Button("Skip", systemImage: "forward") { Task { await model.setState(.skipped, itemID: item.id) } }
                Button("Mark unread", systemImage: "arrow.uturn.backward") { Task { await model.reopenAfterUndo(itemID: item.id) } }
                Button(model.isSaved(item.id) ? "Unsave" : "Save", systemImage: "bookmark") { Task { await model.toggleSaved(item) } }
            }
        }
    }

    // MARK: All / Filtered

    @ViewBuilder
    private var allSection: some View {
        Section {
            if model.allItems.isEmpty {
                StateMessage("No items yet", message: "Refresh to fetch your sources.", systemImage: "tray")
            }
            ForEach(model.allItems) { item in
                NavigationLink(value: item.id) {
                    ItemRow(item: item, sourceTitle: model.source(for: item)?.title ?? "", isSaved: model.isSaved(item.id))
                }
            }
        } footer: {
            Text("Every cached item, newest first. Showing up to 500.")
        }
    }

    @ViewBuilder
    private var filteredSection: some View {
        let filtered = model.edition?.filteredEntries ?? []
        Section {
            if filtered.isEmpty {
                StateMessage(
                    "Nothing filtered",
                    message: "Items matching your muted keywords appear here with the reason. Nothing is deleted.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            }
            ForEach(filtered) { entry in
                if let item = model.itemsByID[entry.itemID] {
                    VStack(alignment: .leading) {
                        NavigationLink(value: item.id) {
                            ItemRow(
                                item: item,
                                sourceTitle: model.source(for: item)?.title ?? "",
                                filterExplanation: entry.filterExplanation
                            )
                        }
                        Button("Show in edition") { Task { await model.restoreFiltered(itemID: item.id) } }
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
            Label("You're caught up with this edition.", systemImage: "checkmark.seal")
                .accessibilityIdentifier("edition-complete")
                .font(.title3.weight(.semibold))
                .foregroundStyle(GwydionColor.ink)
            Text("\(read) read · \(skipped) skipped · \(saved) saved")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(GwydionColor.muted)
            if failed > 0 {
                StatusLabel(
                    String(localized: "\(failed) sources could not be refreshed"),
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
            Button("Review filtered") { segment = .filtered }.buttonStyle(.bordered)
        }
        Button("View saved") { selectTab(.saved) }.buttonStyle(.bordered)
        Button("Start another edition") { Task { await model.startNewEdition() } }.buttonStyle(.bordered)
    }
}

struct OnboardingView: View {
    let model: AppModel
    var selectTab: (AppTab) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: GwydionSpacing.l) {
                GwydionTypography.wordmark("Gwydion")
                Text("The world, distilled.")
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(GwydionColor.ink)
                Text("Follow RSS, Atom and JSON feeds in a calm, chronological edition that ends. Everything stays on this device. No account required.")
                    .foregroundStyle(GwydionColor.muted)
                VStack(alignment: .leading, spacing: GwydionSpacing.s) {
                    Button {
                        selectTab(.sources)
                    } label: {
                        Label("Add a feed or import OPML", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        Task { await model.loadDemo() }
                    } label: {
                        Label("Explore with demo feeds", systemImage: "sparkles.rectangle.stack")
                            .frame(maxWidth: .infinity, minHeight: GwydionSpacing.touchTarget)
                    }
                    .buttonStyle(.bordered)
                    Text("Demo feeds contain synthetic articles and make no network requests.")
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
