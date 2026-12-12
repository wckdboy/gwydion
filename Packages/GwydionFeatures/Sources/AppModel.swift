import Foundation
import GwydionConnectors
import GwydionCore
import GwydionEditions
import GwydionNetworking
import GwydionStorage
import GwydionWebSpaces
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
    let accountService: AccountService
    /// Provider recognition and feed resolution for Add Source (ADR-0004).
    let feedResolver: FeedResolver
    /// Feed images (ADR-0003): its own strict SSRF-safe client, memory + on-disk caches.
    let images: ImagePipeline
    /// Cellular and Low Data Mode, for the video and audio playback decision (issue #44).
    let mediaNetwork = NetworkPathObserver()
    /// Checks a video or audio stream (DNS, redirects, HLS playlist entries) before the player sees it, through its
    /// own strict client that also refuses platforms the user switched off (ADR-0005).
    let mediaPreflight: MediaPreflight
    /// The device's network path (`NWPathMonitor`), which decides when the app says "You're offline".
    let networkPath: (any NetworkPathObserving)?
    /// Experimental web spaces (ADR-0006): the user's spaces and their isolated website data stores.
    public let webSpaces: WebSpaceLibrary
    /// Listen (issue #54): reads one article aloud on the device.
    let listening: ListenController
    /// The on-device Spotlight index of saved items (issue #54); a no-op in tests and on the Mac.
    let savedIndex: any SavedItemIndexing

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
    /// The current network path: `true` satisfied, `false` not, `nil` until the monitor reports (or without one).
    public private(set) var isNetworkAvailable: Bool?
    private var networkPathTask: Task<Void, Never>?
    /// The last Spotlight index update, so the next one waits for it (`inSpotlightOrder`).
    @ObservationIgnored private var spotlightWork: Task<Void, Never>?
    /// Reading-time estimates by item id and content hash (a cache, not UI state, so not observed).
    @ObservationIgnored var readingMinutesMemo: [String: Int?] = [:]
    /// Listen scripts by item id, content hash and source title, so the reader does not rebuild one on every render.
    @ObservationIgnored var listenScriptMemo: [String: ListenScript?] = [:]
    public var transientError: String?
    /// A short confirmation shown briefly over the current screen (e.g. after muting a source).
    public var transientNotice: String?

    public init(
        store: GwydionStore,
        httpClient: any HTTPClient,
        credentials: any CredentialStore = InMemoryCredentialStore(),
        preferences: ReadingPreferences = ReadingPreferences(),
        images: ImagePipeline = ImagePipeline(),
        networkPath: (any NetworkPathObserving)? = nil,
        webSpaces: WebSpaceLibrary? = nil,
        savedIndex: (any SavedItemIndexing)? = nil,
        clock: any Clock = SystemClock()
    ) {
        let bundle = DemoFeedFixtures.makeBundle(referenceDate: clock.now())
        let demo = DemoFeedConnector(bundle: bundle)
        let open = OpenFeedConnector(httpClient: httpClient, clock: clock)
        let mastodonClient = MastodonClient(http: httpClient)
        let mastodon = MastodonTimelineConnector(client: mastodonClient, credentials: credentials, clock: clock)
        let blueskySessions = BlueskySessionManager(http: httpClient, credentials: credentials, clock: clock)
        let bluesky = BlueskyTimelineConnector(sessions: blueskySessions, clock: clock)
        self.store = store
        self.httpClient = httpClient
        self.demoBundle = bundle
        self.preferences = preferences
        self.images = images
        self.networkPath = networkPath
        self.webSpaces = webSpaces ?? WebSpaceLibrary(persistence: UserDefaultsWebSpaceState(), dataStores: WebKitDataStores())
        self.savedIndex = savedIndex ?? NoSavedItemIndex()
        self.listening = ListenController(speed: preferences.listenSpeed) { [weak preferences] speed in
            preferences?.listenSpeed = speed
        }
        self.feedResolver = FeedResolver(http: httpClient)
        self.accountService = AccountService(
            accounts: store,
            sources: store,
            credentials: credentials,
            mastodon: mastodonClient,
            bluesky: BlueskyAuth(http: httpClient, clock: clock),
            blueskySessions: blueskySessions,
            clock: clock
        )
        let gate = preferences.providerGate
        self.mediaPreflight = MediaPreflight(http: URLSessionHTTPClient(
            policy: .default, refusesDestination: { url in gate.current.refusal(for: url) }
        ))
        self.coordinator = FeedRefreshCoordinator(
            sources: store,
            items: store,
            connectorFor: { source -> (any FeedConnector)? in
                // One enforcement point for every path (Add Source, OPML import, existing sources): platforms
                // the app does not offer (YouTube or a robots.txt service while switched off, Reddit) are never fetched.
                guard gate.current.isAvailable(SourcePlatform.identify(feedURL: source.feedURL, provider: source.provider)) else {
                    return nil
                }
                switch source.provider {
                case .demo: return demo
                case .mastodon: return mastodon
                case .bluesky: return bluesky
                case .rss, .atom, .jsonFeed: return open
                }
            },
            clock: clock
        )
        self.engine = EditionEngine(items: store, editions: store, sources: store, clock: clock)
    }

    /// Composition root for the shipping app: on-device SQLite in Application Support.
    /// `inMemory` is used by UI tests so they never touch the user's library.
    public static func live(inMemory: Bool = false) async -> AppModel {
        PerformanceSignposts.beginLaunch()
        // Nothing in the app needs the process-wide cookie store: every HTTP client is ephemeral and sends no
        // cookies, sign-in uses ASWebAuthenticationSession, and web spaces get their own WKWebsiteDataStore. Refusing
        // cookies here keeps media servers (AVPlayer uses the shared store) from setting any (ADR-0005).
        HTTPCookieStorage.shared.cookieAcceptPolicy = .never
        let preferences: ReadingPreferences
        let webSpaces: WebSpaceLibrary
        if inMemory {
            // UI tests start from default preferences each launch, like the in-memory library.
            let suite = "gwydion.uitests"
            UserDefaults.standard.removePersistentDomain(forName: suite)
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            preferences = ReadingPreferences(defaults: defaults)
            webSpaces = WebSpaceLibrary(persistence: UserDefaultsWebSpaceState(defaults: defaults), dataStores: WebKitDataStores())
        } else {
            preferences = ReadingPreferences()
            webSpaces = WebSpaceLibrary(persistence: UserDefaultsWebSpaceState(), dataStores: WebKitDataStores())
        }
        // Feeds, discovery and sign-in never contact a platform the app does not offer, not even through a
        // redirect (ADR-0004; YouTube only when the user turned it on, Reddit ended RSS).
        let gate = preferences.providerGate
        let http = URLSessionHTTPClient(refusesDestination: destinationRule(gate))
        let path = SystemNetworkPathObserver()
        if inMemory, let store = try? await GwydionStore.openInMemory() {
            if ProcessInfo.processInfo.arguments.contains(LargeLibraryFixture.argument) {
                // Profiling only (issue #51): a synthetic large library instead of the empty first-run state.
                try? await LargeLibraryFixture.seed(store)
            }
            return AppModel(
                store: store,
                httpClient: http,
                preferences: preferences,
                images: Self.makeImagePipeline(gate: gate, onDisk: false),
                networkPath: path,
                webSpaces: webSpaces,
                savedIndex: Self.makeSavedIndex(uiTesting: true)
            )
        }
        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("Gwydion", isDirectory: true)
            let store = try await GwydionStore.open(path: directory.appendingPathComponent("gwydion.sqlite").path)
            return AppModel(
                store: store,
                httpClient: http,
                credentials: KeychainCredentialStore(),
                preferences: preferences,
                images: Self.makeImagePipeline(gate: gate),
                networkPath: path,
                webSpaces: webSpaces,
                savedIndex: Self.makeSavedIndex(uiTesting: false)
            )
        } catch {
            // Fall back to an in-memory store so the app can explain the failure instead of crashing. Opening an
            // in-memory database reads no file and no input; it fails only if SQLite cannot allocate memory or the
            // migrations themselves are broken (which every test run would catch), and then there is no store left to
            // run the app on, so `try!` is deliberate (reviewed in issue #52).
            let store = try! await GwydionStore.openInMemory()
            let model = AppModel(store: store, httpClient: http, preferences: preferences, images: Self.makeImagePipeline(gate: gate, onDisk: false), webSpaces: webSpaces)
            model.phase = .failed(error.localizedDescription)
            return model
        }
    }

    /// Spotlight for saved items on iOS; UI tests write to their own named index, never the user's.
    private static func makeSavedIndex(uiTesting: Bool) -> any SavedItemIndexing {
        #if os(iOS)
        SpotlightSavedItemIndex(indexName: uiTesting ? "gwydion-uitests" : nil)
        #else
        NoSavedItemIndex()
        #endif
    }

    /// The feed and image clients' destination check: platforms switched off right now (YouTube and its media hosts,
    /// robots.txt services the user has not turned on, Reddit) are refused before the first request and every redirect.
    static func destinationRule(_ gate: ProviderAvailabilityGate) -> @Sendable (URL) -> String? {
        { url in gate.current.refusal(for: url) }
    }

    /// Images cache in Library/Caches/Images (purgeable by the system, excluded from backups).
    /// Every composition path uses this, so no image request skips the availability rule. `onDisk: false` keeps
    /// images in memory only (UI tests, and the fallback when the library cannot open).
    private static func makeImagePipeline(gate: ProviderAvailabilityGate, onDisk: Bool = true) -> ImagePipeline {
        var caches: URL?
        if onDisk {
            caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }
        // Its own strict client (no local-sources policy), refusing platforms the user switched off, such as YouTube.
        let http = URLSessionHTTPClient(policy: .default, refusesDestination: destinationRule(gate))
        // Demo feed images are drawn on the device (issue #44); every other image goes to the real client.
        return ImagePipeline(
            http: DemoMediaHTTPClient(fallback: http),
            configuration: .init(diskCacheDirectory: caches?.appendingPathComponent("Images", isDirectory: true))
        )
    }

    /// Providers offered right now (YouTube follows the user's Settings choice). Observable through `preferences`.
    public var providerAvailability: ProviderAvailability {
        preferences.providerAvailability
    }

    /// "Load images" off: only what is cached is shown and no image host is contacted.
    public var imagePolicy: ImageNetworkPolicy {
        preferences.loadImages ? .respectsLowDataMode : .cacheOnly
    }

    /// Deletes every cached image (Settings → Clear image cache). `false` when some files could not be deleted.
    @discardableResult
    public func clearImageCache() async -> Bool {
        await images.purgeAll() == 0
    }

    public func imageCacheBytes() async -> Int {
        await images.diskUsage()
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

    /// Offline, or the last refresh reached no source; `nil` when there is nothing to say (see `RefreshNotice`).
    public var refreshNotice: RefreshNotice? {
        RefreshNotice.current(
            report: lastReport,
            isRefreshing: isRefreshing,
            isNetworkAvailable: isNetworkAvailable,
            fetchesNetwork: sources.contains { !$0.isPaused && $0.provider != .demo },
            lastReachedAt: lastSuccessfulRefresh,
            currentSourceIDs: Set(sources.map(\.id))
        )
    }

    public func isSaved(_ itemID: String) -> Bool {
        itemStates[itemID]?.savedAt != nil
    }

    public func source(for item: FeedItem) -> Source? {
        sourcesByID[item.sourceID]
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        startObservingNetworkPath()
        await reload()
        PerformanceSignposts.endLaunch()
        if case .failed = phase { return }
        phase = .ready
        // Web spaces (ADR-0006), even while the switch is off: delete upload copies and data stores no space owns,
        // and finish deletions a previous run could not.
        Task { await webSpaces.cleanUpAtLaunch() }
        // Spotlight matches the library at every launch (an earlier run may have ended mid-update).
        Task { await syncSpotlight() }
        if !sources.isEmpty, isStale {
            await refresh(reason: .launch)
        }
    }

    /// Follows the network path for the life of the model. Passive: a path change never starts a refresh (no
    /// automatic retry loop); it only updates what the offline notice says.
    private func startObservingNetworkPath() {
        guard networkPathTask == nil, let networkPath else { return }
        networkPathTask = Task { [weak self] in
            for await available in networkPath.pathUpdates() {
                guard let self else { return }
                if self.isNetworkAvailable != available { self.isNetworkAvailable = available }
            }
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
        let report = await coordinator.refreshAll(reason: reason)
        // A run cut short (iOS ended a background refresh) says nothing about the sources: keep the previous
        // report, so no "couldn't refresh" notice comes from it, and return at once.
        guard !report.wasCancelled, !Task.isCancelled else { return }
        lastReport = report
        await reload()
    }

    // MARK: - Background refresh (issue #54)

    /// Settings → "Refresh in the background". Off also withdraws the pending request from iOS.
    public func setBackgroundRefresh(_ isOn: Bool) {
        preferences.backgroundRefreshEnabled = isOn
        #if os(iOS)
        BackgroundRefreshScheduler.schedule(isEnabled: isOn)
        #endif
    }

    #if os(iOS)
    /// Asks iOS for the next background refresh, or withdraws the request while the setting is off.
    public func scheduleNextBackgroundRefresh() {
        BackgroundRefreshScheduler.schedule(isEnabled: preferences.backgroundRefreshEnabled)
    }
    #endif

    /// One background run (`BGAppRefreshTask`): fetches like pull to refresh when the policy allows. The active
    /// edition is untouched (it is a frozen snapshot; new items wait for the next edition) and nothing is shown or
    /// notified. Works before the window has loaded the library.
    @discardableResult
    public func performBackgroundRefresh(
        isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        path: NetworkPathSnapshot.Reading
    ) async -> BackgroundRefreshDecision {
        let known = phase == .ready ? sources : ((try? await store.listSources()) ?? [])
        let fetchable = BackgroundRefreshPolicy.fetchableSources(known, availability: providerAvailability)
        let decision = BackgroundRefreshPolicy.decide(BackgroundRefreshConditions(
            isEnabled: preferences.backgroundRefreshEnabled,
            isLowPowerMode: isLowPowerMode,
            isLowDataMode: path.isConstrained,
            isNetworkAvailable: path.isAvailable,
            fetchableSourceCount: fetchable.count,
            // Demo sources are stamped when loaded; only real fetches count.
            lastRefresh: fetchable.compactMap(\.lastFetchedAt).max(),
            now: Date()
        ))
        guard decision == .refresh else { return decision }
        await refresh(reason: .background)
        return decision
    }

    public func startNewEdition() async {
        let signpost = PerformanceSignposts.signposter.beginInterval("Start edition")
        defer { PerformanceSignposts.signposter.endInterval("Start edition", signpost) }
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

    // MARK: - Muting (applies to the next edition; the active edition is a frozen snapshot)

    public func muteSource(id sourceID: String) {
        let title = sourcesByID[sourceID]?.title ?? sourceID
        if preferences.filterRules.muteSource(id: sourceID) {
            transientNotice = String(localized: "Muted “\(title)”. This applies from your next edition.", bundle: .module)
        } else {
            transientNotice = String(localized: "“\(title)” is already muted.", bundle: .module)
        }
    }

    public func muteAuthor(of item: FeedItem) {
        guard let author = item.author, !author.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if preferences.filterRules.muteAuthor(author, sourceID: item.sourceID) {
            transientNotice = String(localized: "Muted “\(author)”. This applies from your next edition.", bundle: .module)
        } else {
            transientNotice = String(localized: "“\(author)” is already muted.", bundle: .module)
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
                await unindexSaved(ids: [String(bookmarkID)])
            } else {
                let now = Date()
                state.savedAt = now
                let source = source(for: item)
                let url = item.canonicalURL ?? source?.siteURL ?? source?.feedURL
                guard let url else { return }
                let bookmark = Bookmark(
                    id: String(bookmarkID),
                    itemID: item.id,
                    url: url,
                    // Social posts have no title; use the start of the post, attributed to its author.
                    title: item.title.isEmpty ? String(item.summary.prefix(120)) : item.title,
                    sourceTitle: item.title.isEmpty ? (item.author ?? source?.title ?? "") : (source?.title ?? ""),
                    savedAt: now,
                    excerpt: item.summary
                )
                try await store.upsertBookmark(bookmark)
                await indexSaved([bookmark])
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
            await indexSaved([bookmark])
            bookmarks = try await store.listBookmarks()
        } catch {
            transientError = error.localizedDescription
        }
    }

    public func removeBookmark(_ bookmark: Bookmark) async {
        do {
            try await store.removeBookmark(id: bookmark.id)
            await unindexSaved(ids: [bookmark.id])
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

    // MARK: - Spotlight (issue #54)

    /// Settings → "Show saved items in Spotlight". Off clears every saved item from the index at once.
    @discardableResult
    public func setSavedItemsInSpotlight(_ isOn: Bool) -> Task<Void, Never> {
        preferences.savedItemsInSpotlight = isOn
        return Task { await syncSpotlight() }
    }

    /// Makes the index match the saved items, or empties it while the setting is off.
    func syncSpotlight() async {
        await inSpotlightOrder { [self] in
            if preferences.savedItemsInSpotlight {
                await savedIndex.replaceAll(with: bookmarks.map(SpotlightRecord.init(bookmark:)))
            } else {
                await savedIndex.removeAll()
            }
        }
    }

    private func indexSaved(_ bookmarks: [Bookmark]) async {
        guard preferences.savedItemsInSpotlight else { return }
        let records = bookmarks.map(SpotlightRecord.init(bookmark:))
        await inSpotlightOrder { [savedIndex] in await savedIndex.index(records) }
    }

    /// Removal from the index happens even while the setting is off (the index may predate turning it off).
    private func unindexSaved(ids: [String]) async {
        await inSpotlightOrder { [savedIndex] in await savedIndex.remove(ids: ids) }
    }

    /// Index updates run one after another in the order they were asked for, so turning the setting off and on
    /// quickly, or saving during the launch re-index, cannot leave the index out of step.
    private func inSpotlightOrder(_ work: @escaping @MainActor () async -> Void) async {
        let previous = spotlightWork
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        spotlightWork = task
        await task.value
    }

    public func exportBookmarksJSON() throws -> Data {
        try BookmarkExporter.exportJSON(bookmarks)
    }

    public func exportBookmarksMarkdown() -> String {
        BookmarkExporter.exportMarkdown(bookmarks)
    }

    // MARK: - Search

    /// Most results one search returns (a page; the header says "100+" when it is full).
    public static let searchResultLimit = 100

    public func search(_ text: String) async -> [SearchResult] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        do {
            return try await store.search(SearchQuery(text: trimmed, limit: Self.searchResultLimit))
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

    /// Offline recognition of what the user typed, for live hints in Add Source. Never touches the network.
    public func recognizeSource(_ input: String) -> ProviderRecognition {
        feedResolver.recognize(input)
    }

    /// Resolves user input to subscribable feeds through `FeedResolver` (ADR-0004): documented feed URL
    /// patterns and standard `<link rel="alternate">` autodiscovery only; no third-party service is used.
    /// Platforms the app does not offer yet (`ProviderAvailability`) are refused, never added.
    public func discoverFeeds(from input: String) async throws -> [DiscoveredFeed] {
        let availability = providerAvailability
        switch feedResolver.recognize(input) {
        case let .plan(plan) where !availability.isAvailable(plan.platform):
            throw GwydionError.unsupported(availability.unavailableReason(plan.platform))
        case let .unsupported(name, _) where availability.heldBack(named: name) != nil:
            // e.g. a YouTube video link: say YouTube is not available, rather than "paste a channel link".
            throw GwydionError.unsupported(availability.unavailableReason(availability.heldBack(named: name)!))
        default:
            break
        }
        let feeds = try await feedResolver.resolve(input)
        let offered = feeds.filter { availability.isAvailable($0.platform) }
        if offered.isEmpty, let held = feeds.first {
            throw GwydionError.unsupported(availability.unavailableReason(held.platform))
        }
        return offered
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
            // A success here shows sources can be reached again: its fetch time hides an older all-failed report.
            _ = await coordinator.refresh(sourceID: id, reason: .initialImport)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }

    /// What an OPML import added and skipped.
    public struct OPMLImportSummary: Sendable, Equatable {
        public let imported: Int
        public let duplicates: Int
        public let rejected: Int
        /// Entries for platforms the app does not offer (YouTube or a robots.txt service while switched off, Reddit).
        public let unavailable: Int
    }

    public func importOPML(_ data: Data) async -> OPMLImportSummary? {
        do {
            let result = try OPMLCodec.parse(data: data)
            let existing = Set(sources.map(\.id))
            var imported = 0
            var unavailable = 0
            let availability = providerAvailability
            for entry in result.entries {
                guard availability.isAvailable(SourcePlatform.identify(feedURL: entry.feedURL, provider: entry.provider)) else {
                    unavailable += 1
                    continue
                }
                let id = ContentHasher.stableSourceID(feedURL: entry.feedURL)
                guard !existing.contains(id) else { continue }
                imported += 1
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
            return OPMLImportSummary(
                imported: imported,
                duplicates: result.duplicateCount,
                rejected: result.rejectedCount,
                unavailable: unavailable
            )
        } catch {
            transientError = error.localizedDescription
            return nil
        }
    }

    public func exportOPML() -> String {
        // Account timelines are not feeds and carry no portable URL; demo sources are synthetic.
        OPMLCodec.export(sources: sources.filter { $0.provider != .demo && !$0.provider.requiresAccount })
    }

    // MARK: - Accounts

    public func beginMastodonLogin(server: String) async throws -> PendingMastodonLogin {
        try await accountService.beginMastodonLogin(serverInput: server)
    }

    public func completeMastodonLogin(_ pending: PendingMastodonLogin, callbackURL: URL) async throws {
        let account = try await accountService.completeMastodonLogin(pending, callbackURL: callbackURL)
        await refreshAccount(account)
    }

    public func beginBlueskyLogin(handle: String) async throws -> PendingBlueskyLogin {
        try await accountService.beginBlueskyLogin(handleInput: handle)
    }

    public func completeBlueskyLogin(_ pending: PendingBlueskyLogin, callbackURL: URL) async throws {
        let account = try await accountService.completeBlueskyLogin(pending, callbackURL: callbackURL)
        await refreshAccount(account)
    }

    private func refreshAccount(_ account: Account) async {
        if let source = try? await store.listSources().first(where: { $0.accountID == account.id }) {
            _ = await coordinator.refresh(sourceID: source.id, reason: .initialImport)
        }
        await reload()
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
    /// An account's timeline is removed with its account: token revoked, Keychain entry deleted.
    public func remove(_ source: Source) async {
        do {
            // Read the cached image URLs before the rows go (charter: removal cascades to caches). URLs that
            // another source still uses are left out by the store.
            // Best effort: a failed lookup must never block removing the source itself.
            let mediaURLs: [URL]
            if let accountID = source.accountID {
                mediaURLs = (try? await store.cachedMediaURLs(forAccountID: accountID)) ?? []
                try await accountService.removeAccount(id: accountID)
            } else {
                mediaURLs = (try? await store.cachedMediaURLs(forSourceID: source.id)) ?? []
                try await store.removeSource(id: source.id)
            }
            await images.purge(urls: mediaURLs)
            await reload()
        } catch {
            transientError = error.localizedDescription
        }
    }
}
