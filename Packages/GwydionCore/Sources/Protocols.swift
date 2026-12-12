import Foundation

public enum FetchReason: String, Sendable, Codable {
    case launch
    case manualRefresh
    case background
    case initialImport
}

public struct FetchRequest: Sendable, Equatable {
    public let source: Source
    public let cursor: FetchCursor?
    public let pageSize: Int
    public let reason: FetchReason

    public init(
        source: Source,
        cursor: FetchCursor? = nil,
        pageSize: Int = 200,
        reason: FetchReason = .manualRefresh
    ) {
        self.source = source
        self.cursor = cursor
        self.pageSize = pageSize
        self.reason = reason
    }
}

public struct FetchPage: Sendable, Equatable {
    public let items: [FeedItem]
    public let nextCursor: FetchCursor?
    public let notModified: Bool
    public let resolvedSourceTitle: String?
    public let resolvedSiteURL: URL?
    public let warnings: [String]

    public init(
        items: [FeedItem],
        nextCursor: FetchCursor? = nil,
        notModified: Bool = false,
        resolvedSourceTitle: String? = nil,
        resolvedSiteURL: URL? = nil,
        warnings: [String] = []
    ) {
        self.items = items
        self.nextCursor = nextCursor
        self.notModified = notModified
        self.resolvedSourceTitle = resolvedSourceTitle
        self.resolvedSiteURL = resolvedSiteURL
        self.warnings = warnings
    }
}

public protocol FeedConnector: Sendable {
    var capabilities: ConnectorCapabilities { get }
    func fetch(_ request: FetchRequest) async throws -> FetchPage
}

public protocol Clock: Sendable {
    func now() -> Date
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
}

public struct FixedClock: Clock {
    public let date: Date
    public init(date: Date) { self.date = date }
    public func now() -> Date { date }
}

public protocol SourceRepository: Sendable {
    func listSources() async throws -> [Source]
    func source(id: String) async throws -> Source?
    func upsertSource(_ source: Source) async throws
    func updateSourceHealth(id: String, health: SourceHealth, lastFetchedAt: Date?, errorMessage: String?) async throws
    func setSourcePaused(id: String, isPaused: Bool) async throws
    func removeSource(id: String) async throws
    func cursor(forSourceID sourceID: String) async throws -> FetchCursor?
    /// Records a provider-requested back-off (e.g. HTTP 429 `Retry-After`) without touching
    /// items, conditional-GET validators or the last successful fetch time.
    func deferFetch(sourceID: String, until: Date) async throws
}

public protocol ItemRepository: Sendable {
    func ingest(
        items: [FeedItem],
        cursor: FetchCursor?,
        sourceID: String,
        fetchedAt: Date
    ) async throws -> IngestSummary
    func listItems(sourceID: String?, limit: Int, offset: Int) async throws -> [FeedItem]
    func items(ids: [String]) async throws -> [FeedItem]
    /// Which of `ids` are still accessible, without loading the items (edition reconciliation).
    func accessibleItemIDs(_ ids: [String]) async throws -> Set<String>
    func item(id: String) async throws -> FeedItem?
    func deleteItem(id: String) async throws
    func itemState(itemID: String) async throws -> ItemState
    func itemStates(itemIDs: [String]) async throws -> [String: ItemState]
    func saveItemState(_ state: ItemState) async throws
    func countUnreadItems(ingestedAfter date: Date?) async throws -> Int
    /// Unhandled (neither read nor skipped) items from non-paused sources that were ingested at or
    /// before `cutoff`, optionally limited to a reading window, in chronological edition order
    /// (`publishedAt DESC, ingestedAt DESC, id ASC`).
    func listEditionCandidates(
        ingestedAtOrBefore cutoff: Date,
        publishedOnOrAfter windowStart: Date?
    ) async throws -> [FeedItem]
}

extension ItemRepository {
    /// Default: the IDs `items(ids:)` returns. Stores override this with a cheaper lookup.
    public func accessibleItemIDs(_ ids: [String]) async throws -> Set<String> {
        Set(try await items(ids: ids).map(\.id))
    }
}

public protocol EditionRepository: Sendable {
    func activeEdition() async throws -> EditionSnapshot?
    func saveEditionSnapshot(_ snapshot: EditionSnapshot) async throws
    func updateEditionEntry(
        editionID: String,
        itemID: String,
        completionState: EditionEntryState,
        isFiltered: Bool?,
        filterExplanation: String?
    ) async throws
    func setEditionStatus(editionID: String, status: EditionStatus) async throws
    func removeEditionEntries(editionID: String, missingItemIDs: [String]) async throws
}

public protocol BookmarkRepository: Sendable {
    func listBookmarks() async throws -> [Bookmark]
    func bookmark(id: String) async throws -> Bookmark?
    func upsertBookmark(_ bookmark: Bookmark) async throws
    func removeBookmark(id: String) async throws
}

public protocol FullTextSearchRepository: Sendable {
    func search(_ query: SearchQuery) async throws -> [SearchResult]
}

/// Secret storage (Keychain in production). Keys are opaque; values are never logged.
public protocol CredentialStore: Sendable {
    func save(_ secret: Data, for key: String) throws
    func load(_ key: String) throws -> Data?
    func delete(_ key: String) throws
}

public protocol AccountRepository: Sendable {
    func listAccounts() async throws -> [Account]
    func account(id: String) async throws -> Account?
    func upsertAccount(_ account: Account) async throws
    /// Deletes the account and, in the same transaction, every source it owns (cascading to items,
    /// attachments, cursors, item states, search rows and edition entries).
    func removeAccount(id: String) async throws
}

/// Test and preview credential store. Not for production use.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func save(_ secret: Data, for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[key] = secret
    }

    public func load(_ key: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    public func delete(_ key: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[key] = nil
    }

    public var keys: [String] {
        lock.lock(); defer { lock.unlock() }
        return Array(values.keys)
    }
}
