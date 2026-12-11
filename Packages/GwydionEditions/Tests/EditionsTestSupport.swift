import Foundation
import Synchronization
import GwydionCore
import GwydionStorage

let t0 = Date(timeIntervalSince1970: 1_800_000_000)

func hours(_ h: Double) -> TimeInterval { h * 3600 }

/// Thread-safe, manually advanced clock.
final class MutableClock: Clock, Sendable {
    private let current: Mutex<Date>
    init(_ date: Date) { current = Mutex(date) }
    func now() -> Date { current.withLock { $0 } }
    func advance(by seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// Deterministic sequential ID generator for editions.
final class SequentialIDs: Sendable {
    private let counter = Mutex(0)
    func next() -> String {
        counter.withLock { value in
            value += 1
            return "ed\(value)"
        }
    }
}

func makeSource(_ id: String, title: String? = nil, isPaused: Bool = false) -> Source {
    Source(
        id: id,
        feedURL: URL(string: "https://\(id).example.com/feed.xml")!,
        title: title ?? "Source \(id)",
        isPaused: isPaused
    )
}

func makeItem(
    sourceID: String = "a",
    _ externalID: String,
    id: String? = nil,
    title: String? = nil,
    publishedAt: Date = t0,
    ingestedAt: Date = t0
) -> FeedItem {
    let title = title ?? "Item \(externalID)"
    return FeedItem(
        id: id ?? externalID,
        sourceID: sourceID,
        externalID: externalID,
        canonicalURL: URL(string: "https://\(sourceID).example.com/\(externalID)"),
        publishedAt: publishedAt,
        ingestedAt: ingestedAt,
        title: title,
        summary: "Summary of \(title)",
        sanitizedBody: "Body of \(title)",
        contentHash: ContentHasher.sha256Hex(title)
    )
}

func makeStore(sources: [Source] = [makeSource("a")]) async throws -> GwydionStore {
    let store = try await GwydionStore.openInMemory()
    for source in sources {
        try await store.upsertSource(source)
    }
    return store
}

extension GwydionStore {
    func editionStatus(_ id: String) async throws -> String? {
        try await database.query("SELECT status FROM editions WHERE id = ?;", bindings: [.text(id)]).first?.string("status")
    }

    func editionEntryIDs(_ id: String) async throws -> [String] {
        try await database.query(
            "SELECT item_id FROM edition_entries WHERE edition_id = ? ORDER BY position ASC;",
            bindings: [.text(id)]
        ).compactMap { $0.string("item_id") }
    }
}

/// Scripted `FeedConnector` that counts fetches and can delay to widen race windows.
final class StubConnector: FeedConnector, Sendable {
    let capabilities: ConnectorCapabilities = .openFeedDefault
    private let calls = Mutex<[FetchRequest]>([])
    private let delayNanoseconds: UInt64
    private let handler: @Sendable (FetchRequest, Int) throws -> FetchPage

    init(delayNanoseconds: UInt64 = 0, handler: @escaping @Sendable (FetchRequest, Int) throws -> FetchPage) {
        self.delayNanoseconds = delayNanoseconds
        self.handler = handler
    }

    var callCount: Int { calls.withLock { $0.count } }
    var requests: [FetchRequest] { calls.withLock { $0 } }

    func fetch(_ request: FetchRequest) async throws -> FetchPage {
        let index = calls.withLock { calls in
            calls.append(request)
            return calls.count
        }
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return try handler(request, index)
    }
}
