import Foundation
import GwydionConnectors
import GwydionCore
import GwydionEditions
import GwydionNetworking
import GwydionStorage
import Observation

/// Main-actor UI state. All I/O, parsing and SQLite work runs on the storage, refresh and edition
/// actors; this type only awaits their results.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    // Dependencies
    let store: GwydionStore
    let coordinator: FeedRefreshCoordinator
    let engine: EditionEngine
    let httpClient: any HTTPClient
    let demoBundle: DemoFeedFixtures.Bundle
    let preferences: ReadingPreferences

    // State
    public private(set) var phase: Phase = .loading
    public private(set) var sources: [Source] = []
    public private(set) var edition: EditionSnapshot?
    public private(set) var itemsByID: [String: FeedItem] = [:]
    public private(set) var itemStates: [String: ItemState] = [:]
    public private(set) var allItems: [FeedItem] = []
    public private(set) var bookmarks: [Bookmark] = []
    public private(set) var newArrivals = 0
    public private(set) var isRefreshing = false
    public private(set) var lastReport: RefreshReport?
    public var transientError: String?

    public init(
        store: GwydionStore,
        httpClient: any HTTPClient,
        preferences: ReadingPreferences = ReadingPreferences(),
        clock: any Clock = SystemClock()
    ) {
        let bundle = DemoFeedFixtures.makeBundle(referenceDate: clock.now())
        let demo = DemoFeedConnector(bundle: bundle)
        let open = OpenFeedConnector(httpClient: httpClient, clock: clock)
        self.store = store
        self.httpClient = httpClient
        self.demoBundle = bundle
        self.preferences = preferences
        self.coordinator = FeedRefreshCoordinator(
            sources: store,
            items: store,
            connectorFor: { source -> (any FeedConnector)? in source.provider == .demo ? demo : open },
            clock: clock
        )
        self.engine = EditionEngine(items: store, editions: store, clock: clock)
    }

    /// Composition root for the shipping app: on-device SQLite in Application Support.
    /// `inMemory` is used by UI tests so they never touch the user's library.
    public static func live(inMemory: Bool = false) async -> AppModel {
        let http = URLSessionHTTPClient()
        if inMemory, let store = try? await GwydionStore.openInMemory() {
            return AppModel(store: store, httpClient: http, preferences: ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.uitests") ?? .standard))
        }
        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("Gwydion", isDirectory: true)
            let store = try await GwydionStore.open(path: directory.appendingPathComponent("gwydion.sqlite").path)
            return AppModel(store: store, httpClient: http)
        } catch {
            // Fall back to an in-memory store so the app can explain the failure instead of crashing.
            let store = try! await GwydionStore.openInMemory()
            let model = AppModel(store: store, httpClient: http)
            model.phase = .failed(error.localizedDescription)
            return model
        }
    }

    // MARK: - Derived

    public var sourcesByID: [String: Source] {
        Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
    }

    public var lastSuccessfulRefresh: Date? {
        sources.compactMap(\.lastFetchedAt).max()
    }

    public var sourcesNeedingAttention: [Source] {
        sources.filter { !$0.isPaused && $0.health != .healthy }
    }

    public func isSaved(_ itemID: String) -> Bool {
        itemStates[itemID]?.savedAt != nil
    }

    public func source(for item: FeedItem) -> Source? {
        sourcesByID[item.sourceID]
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        await reload()
        if case .failed = phase { return }
        phase = .ready
        if !sources.isEmpty, isStale {
            await refresh(reason: .launch)
        }
    }

    private var isStale: Bool {
        guard let last = lastSuccessfulRefresh else { return true }
        return Date().timeIntervalSince(last) > 30 * 60
    }

    /// Reloads all UI state from local storage (works fully offline).
    public func reload() async {
        do {
            sources = try await store.listSources()
            edition = try await engine.current()
            allItems = try await store.listItems(sourceID: nil, limit: 500, offset: 0)
            bookmarks = try await store.listBookmarks()
            var ids = Set(allItems.map(\.id))
            var lookup = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })
            if let edition {
                let missing = edition.entries.map(\.itemID).filter { lookup[$0] == nil }
                for item in try await store.items(ids: missing) { lookup[item.id] = item }
                ids.formUnion(edition.entries.map(\.itemID))
            }
            itemsByID = lookup
            itemStates = try await store.itemStates(itemIDs: Array(ids))
            newArrivals = edition == nil ? 0 : try await engine.newArrivalsCount()
        } catch {
            transientError = error.localizedDescription
        }
    }

    // MARK: - Refresh & editions

    public func refresh(reason: FetchReason = .manualRefresh) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastReport = await coordinator.refreshAll(reason: reason)
        await reload()
    }

    public func startNewEdition() async {
        do {
            edition = try await engine.startNewEdition(policy: preferences.editionPolicy)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func setState(_ state: EditionEntryState, itemID: String) async {
        do {
            var snapshot = try await engine.setState(state, itemID: itemID)
            if snapshot.isReadyToComplete, !snapshot.visibleEntries.isEmpty {
                snapshot = try await engine.complete()
            }
            edition = snapshot
            itemStates[itemID] = try await store.itemState(itemID: itemID)
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func restoreFiltered(itemID: String) async {
        do {
            edition = try await engine.restoreFiltered(itemID: itemID)
        } catch {
            transientError = error.localizedDescription
        }
    }

    /// Undo for the last handled entry of a completed edition: re-opens it as active.
    public func reopenAfterUndo(itemID: String) async {
        guard let snapshot = edition else { return }
        do {
            if snapshot.edition.status == .completed {
                try await store.setEditionStatus(editionID: snapshot.edition.id, status: .active)
            }
            await setState(.unread, itemID: itemID)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }

    // MARK: - Saved

    public func toggleSaved(_ item: FeedItem) async {
        do {
            var state = try await store.itemState(itemID: item.id)
            let bookmarkID = "bm_" + item.id.prefix(24)
            if state.savedAt != nil {
                state.savedAt = nil
                try await store.removeBookmark(id: String(bookmarkID))
            } else {
                let now = Date()
                state.savedAt = now
                let source = source(for: item)
                let url = item.canonicalURL ?? source?.siteURL ?? source?.feedURL
                guard let url else { return }
                try await store.upsertBookmark(
                    Bookmark(
                        id: String(bookmarkID),
                        itemID: item.id,
                        url: url,
                        title: item.title,
                        sourceTitle: source?.title ?? "",
                        savedAt: now,
                        excerpt: item.summary
                    )
                )
            }
            try await store.saveItemState(state)
            itemStates[item.id] = state
            bookmarks = try await store.listBookmarks()
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func updateBookmark(_ bookmark: Bookmark) async {
        do {
            try await store.upsertBookmark(bookmark)
            bookmarks = try await store.listBookmarks()
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func removeBookmark(_ bookmark: Bookmark) async {
        do {
            try await store.removeBookmark(id: bookmark.id)
            if let itemID = bookmark.itemID {
                var state = try await store.itemState(itemID: itemID)
                state.savedAt = nil
                try await store.saveItemState(state)
                itemStates[itemID] = state
            }
            bookmarks = try await store.listBookmarks()
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func exportBookmarksJSON() throws -> Data {
        try BookmarkExporter.exportJSON(bookmarks)
    }

    public func exportBookmarksMarkdown() -> String {
        BookmarkExporter.exportMarkdown(bookmarks)
    }

    // MARK: - Search

    public func search(_ text: String) async -> [SearchResult] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        do {
            return try await store.search(SearchQuery(text: trimmed, limit: 100))
        } catch {
            transientError = error.localizedDescription
            return []
        }
    }

    // MARK: - Sources

    public func loadDemo() async {
        do {
            for source in demoBundle.sources {
                try await store.upsertSource(source)
                _ = try await store.ingest(
                    items: demoBundle.itemsBySourceID[source.id] ?? [],
                    cursor: nil,
                    sourceID: source.id,
                    fetchedAt: Date()
                )
            }
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }

    /// Resolves user input to subscribable feeds: the URL itself if it is a feed, otherwise the
    /// standard `<link rel="alternate">` feeds advertised by the page. No third-party service is used.
    public func discoverFeeds(from input: String) async throws -> [DiscoveredFeed] {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text) else {
            throw GwydionError.unsafeURL(String(localized: "Not a valid web address.", bundle: .module))
        }
        let safe = try URLValidator.validateFetchURL(url)
        let response = try await httpClient.perform(
            HTTPRequest(url: safe, headers: ["Accept": "application/feed+json, application/atom+xml, application/rss+xml, text/html;q=0.8, */*;q=0.5"])
        )
        if let parsed = try? SyndicationParser.parse(
            data: response.body,
            sourceID: "probe",
            feedURL: response.finalURL,
            ingestedAt: Date(),
            maxItems: 1
        ) {
            return [DiscoveredFeed(url: response.finalURL, title: parsed.title, provider: parsed.provider)]
        }
        let html = String(decoding: response.body.prefix(512 * 1024), as: UTF8.self)
        let found = FeedDiscovery.discover(inHTML: html, baseURL: response.finalURL)
        guard !found.isEmpty else {
            throw GwydionError.unsupported(String(localized: "No RSS, Atom or JSON Feed was found at that address.", bundle: .module))
        }
        return found
    }

    public func subscribe(to feed: DiscoveredFeed, group: String = "General") async {
        let id = ContentHasher.stableSourceID(feedURL: feed.url)
        let title = feed.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = Source(
            id: id,
            feedURL: feed.url,
            title: (title?.isEmpty == false ? title : nil) ?? feed.url.host ?? feed.url.absoluteString,
            groupName: group,
            provider: feed.provider
        )
        do {
            try await store.upsertSource(source)
            _ = await coordinator.refresh(sourceID: id, reason: .initialImport)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func importOPML(_ data: Data) async -> OPMLImportResult? {
        do {
            let result = try OPMLCodec.parse(data: data)
            let existing = Set(sources.map(\.id))
            for entry in result.entries {
                let id = ContentHasher.stableSourceID(feedURL: entry.feedURL)
                guard !existing.contains(id) else { continue }
                try await store.upsertSource(
                    Source(
                        id: id,
                        feedURL: entry.feedURL,
                        siteURL: entry.siteURL,
                        title: entry.title.isEmpty ? (entry.feedURL.host ?? entry.feedURL.absoluteString) : entry.title,
                        groupName: entry.groupName,
                        provider: entry.provider
                    )
                )
            }
            await reload()
            await refresh(reason: .initialImport)
            return result
        } catch {
            transientError = error.localizedDescription
            return nil
        }
    }

    public func exportOPML() -> String {
        OPMLCodec.export(sources: sources.filter { $0.provider != .demo })
    }

    public func setPaused(_ source: Source, paused: Bool) async {
        do {
            try await store.setSourcePaused(id: source.id, isPaused: paused)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }

    /// Removes a source and cascades its items, cursor, states, search rows and edition entries.
    public func remove(_ source: Source) async {
        do {
            try await store.removeSource(id: source.id)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }
}
