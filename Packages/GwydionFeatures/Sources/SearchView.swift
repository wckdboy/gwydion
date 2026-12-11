import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Offline full-text search over locally cached, sanitized text. No query leaves the device.
struct SearchView: View {
    let model: AppModel
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searchedQuery = ""

    var body: some View {
        NavigationStack {
            content
                .background(GwydionColor.canvas)
                .navigationTitle(Text("Search", bundle: .module))
                .navigationDestination(for: String.self) { itemID in
                    ReaderView(model: model, itemID: itemID)
                }
                .searchable(text: $query, prompt: Text("Titles, authors and text", bundle: .module))
                .task(id: query) {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    let current = query
                    let found = await model.search(current)
                    guard !Task.isCancelled else { return }
                    results = found
                    searchedQuery = current
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            StateMessage(
                Text("Search your library", bundle: .module),
                message: Text("Searches cached articles on this device, even offline.", bundle: .module),
                systemImage: "magnifyingglass"
            )
        } else if results.isEmpty && searchedQuery == query {
            ContentUnavailableView.search(text: query)
        } else {
            List(results) { result in
                NavigationLink(value: result.item.id) {
                    VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                        Text(result.item.title).font(.headline).foregroundStyle(GwydionColor.ink)
                        Text(result.snippet).font(.subheadline).foregroundStyle(GwydionColor.muted).lineLimit(3)
                        HStack {
                            Text(result.sourceTitle)
                            Text(result.item.publishedAt, format: .dateTime.year().month().day())
                        }
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .scrollContentBackground(.hidden)
            .readableColumn()
        }
    }
}
