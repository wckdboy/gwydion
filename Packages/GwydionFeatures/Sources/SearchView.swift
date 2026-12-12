import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Offline full-text search over locally cached, sanitized text. No query leaves the device.
struct SearchView: View {
    let model: AppModel
    /// Text to search for, from the "Search Gwydion" shortcut (issue #54); cleared once applied.
    var queryRequest: Binding<String?> = .constant(nil)
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searchedQuery = ""

    @State private var selection: String?
    /// Compact width: the pushed result (regular width uses `selection` instead).
    @State private var path: [String] = []
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.selectAppTab) private var selectAppTab
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        layout.syncsOpenItem(sizeClass: sizeClass, selection: $selection, path: $path)
            .onChange(of: queryRequest.wrappedValue, initial: true) { _, text in
                guard let text else { return }
                path = []
                selection = nil
                query = text
                queryRequest.wrappedValue = nil
            }
    }

    @ViewBuilder
    private var layout: some View {
        if sizeClass == .regular {
            ListDetailLayout {
                searchColumn
            } detail: {
                if let selection {
                    ReaderView(model: model, itemID: selection).id(selection)
                } else {
                    SplitDetailPlaceholder(
                        title: Text("Select a result to read", bundle: .module),
                        message: Text("Results come from articles stored on this device.", bundle: .module),
                        systemImage: "doc.text.magnifyingglass"
                    )
                }
            }
        } else {
            NavigationStack(path: $path) {
                searchColumn
                    .navigationDestination(for: String.self) { itemID in
                        ReaderView(model: model, itemID: itemID)
                    }
            }
        }
    }

    private var searchColumn: some View {
        content
            .gwydionBackdrop()
            .navigationTitle(Text("Search", bundle: .module))
            .searchable(text: $query, placement: searchPlacement, prompt: Text("Titles, authors and text", bundle: .module))
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                let current = query
                let found = await model.search(current)
                guard !Task.isCancelled else { return }
                results = found
                searchedQuery = current
                if let selection, !found.contains(where: { $0.item.id == selection }) { self.selection = nil }
            }
    }

    /// The system placement (iOS 26: the search tab's field at the bottom on iPhone, in the toolbar on iPad), except
    /// at accessibility text sizes, where the field moves to an always-visible drawer under the title: there a
    /// scrolling state message would otherwise hide it until the reader pulled the content down.
    private var searchPlacement: SearchFieldPlacement {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize ? .navigationBarDrawer(displayMode: .always) : .automatic
        #else
        .automatic
        #endif
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    /// Empty library, no query, no results and results are four different states, each with its own message.
    @ViewBuilder
    private var content: some View {
        if model.allItems.isEmpty && trimmedQuery.isEmpty {
            StateMessage(
                Text("Nothing to search yet", bundle: .module),
                message: Text("Articles from your sources are stored on this device as they arrive, and you can search them here, even offline.", bundle: .module),
                systemImage: "magnifyingglass"
            ) {
                if let selectAppTab {
                    Button(LocalizedStringResource("Go to Sources", bundle: .module)) { selectAppTab(.sources) }
                        .gwydionSecondaryButton()
                }
            }
        } else if trimmedQuery.isEmpty {
            StateMessage(
                Text("Search your library", bundle: .module),
                message: Text("Searches cached articles on this device, even offline.", bundle: .module),
                systemImage: "magnifyingglass"
            )
        } else if results.isEmpty && searchedQuery == query {
            StateMessage(
                Text("No results for “\(trimmedQuery)”", bundle: .module),
                message: Text("Only articles stored on this device are searched. Check the spelling or try fewer words.", bundle: .module),
                systemImage: "doc.text.magnifyingglass"
            )
            .accessibilityIdentifier("search-no-results")
        } else {
            List(selection: sizeClass == .regular ? $selection : nil) {
                Section {
                    ForEach(results) { result in
                        SelectableLink(value: result.item.id, isSplit: sizeClass == .regular, isSelected: selection == result.item.id) {
                            SearchResultRow(result: result)
                        }
                    }
                } header: {
                    if searchedQuery == query {
                        // The search stops at its limit, so a full page says "100+ results", not "100 results".
                        if results.count >= AppModel.searchResultLimit {
                            Text("Search results at the limit: \(AppModel.searchResultLimit)", bundle: .module)
                        } else {
                            Text("\(results.count) results", bundle: .module)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .glassScrollEdges()
            .cardRowSpacing()
            .readableColumn()
        }
    }
}

/// One search hit. Title-less social posts lead with the matching snippet instead of an empty
/// headline; colours follow the on-accent flag when the row is selected in a split view.
struct SearchResultRow: View {
    let result: SearchResult
    @Environment(\.gwydionOnAccent) private var onAccent

    private var ink: Color { onAccent ? GwydionColor.canvas : GwydionColor.ink }
    private var muted: Color { onAccent ? GwydionColor.canvas.opacity(0.85) : GwydionColor.muted }

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
            if result.item.title.isEmpty {
                Text(verbatim: result.snippet).font(.body).foregroundStyle(ink).lineLimit(4)
            } else {
                Text(verbatim: result.item.title).font(.headline).foregroundStyle(ink)
                Text(verbatim: result.snippet).font(.subheadline).foregroundStyle(muted).lineLimit(3)
            }
            HStack {
                Text(verbatim: result.item.author.map { "\(result.sourceTitle) · \($0)" } ?? result.sourceTitle)
                    .lineLimit(1)
                Text(result.item.publishedAt, format: .dateTime.year().month().day())
            }
            .font(.footnote)
            .foregroundStyle(muted)
        }
        .accessibilityElement(children: .combine)
    }
}
