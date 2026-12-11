import Foundation
import Synchronization
import GwydionCore
import GwydionNetworking

/// Thread-safe, manually advanced clock for deterministic tests.
final class MutableClock: Clock, Sendable {
    private let current: Mutex<Date>

    init(_ date: Date) {
        current = Mutex(date)
    }

    func now() -> Date {
        current.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    func set(_ date: Date) {
        current.withLock { $0 = date }
    }
}

/// Records requests and replays a scripted response. Never touches the network.
final class StubHTTPClient: HTTPClient, Sendable {
    private let state = Mutex<[HTTPRequest]>([])
    private let handler: @Sendable (HTTPRequest) throws -> HTTPResponse

    init(handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    var requests: [HTTPRequest] { state.withLock { $0 } }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        state.withLock { $0.append(request) }
        return try handler(request)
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

func makeItem(
    sourceID: String,
    externalID: String,
    title: String? = nil,
    publishedAt: Date,
    ingestedAt: Date
) -> FeedItem {
    let title = title ?? "Item \(externalID)"
    return FeedItem(
        id: ContentHasher.stableItemID(sourceID: sourceID, externalID: externalID),
        sourceID: sourceID,
        externalID: externalID,
        canonicalURL: URL(string: "https://example.com/\(externalID)"),
        publishedAt: publishedAt,
        ingestedAt: ingestedAt,
        title: title,
        summary: "Summary of \(title)",
        sanitizedBody: "Body of \(title)",
        contentHash: ContentHasher.sha256Hex(title)
    )
}
