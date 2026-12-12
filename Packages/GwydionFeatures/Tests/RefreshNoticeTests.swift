import Foundation
import Testing
import GwydionConnectors
import GwydionCore
import GwydionNetworking
import GwydionStorage
@testable import GwydionFeatures

/// The refresh-trouble notice on Today and Sources (review of PR #47): "offline" follows the network path, never
/// one dead domain; the notice clears when the path returns, when a source is reached later (whatever order the
/// results arrive in), and when the last failing source is removed.
@Suite("Refresh notice")
struct RefreshNoticeTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let updated = SourceRefreshOutcome.updated(IngestSummary(sourceID: "s", insertedCount: 1, updatedCount: 0, totalProcessed: 1))

    private func report(_ outcomes: [SourceRefreshOutcome]) -> RefreshReport {
        RefreshReport(
            startedAt: start,
            finishedAt: start.addingTimeInterval(2),
            results: outcomes.enumerated().map { SourceRefreshResult(sourceID: "s\($0)", sourceTitle: "Source \($0)", outcome: $1) }
        )
    }

    private func notice(
        _ report: RefreshReport?,
        refreshing: Bool = false,
        network: Bool? = true,
        fetchesNetwork: Bool = true,
        reached: Date? = nil,
        sources: Set<String> = ["s0", "s1", "s2"]
    ) -> RefreshNotice? {
        RefreshNotice.current(
            report: report,
            isRefreshing: refreshing,
            isNetworkAvailable: network,
            fetchesNetwork: fetchesNetwork,
            lastReachedAt: reached,
            currentSourceIDs: sources
        )
    }

    @Test("Online with one dead domain among working sources: no notice")
    func oneDeadDomain() {
        #expect(notice(report([updated, .failed(.hostNotFound("gone.example")), .notModified])) == nil)
    }

    @Test("Online and every source unreachable: could not refresh, never offline")
    func allFailedOnline() {
        #expect(notice(report([.failed(.hostNotFound("a.example")), .failed(.transient("boom"))])) == .couldNotRefresh)
    }

    @Test("An unsatisfied path is offline, with or without a report, while a source would use the network")
    func pathUnsatisfied() {
        #expect(notice(nil, network: false) == .offline)
        #expect(notice(report([updated]), network: false) == .offline)
        #expect(notice(nil, network: false, fetchesNetwork: false) == nil, "Demo feeds never fetch, so offline does not matter")
    }

    @Test("An offline report clears as soon as the path is satisfied; unknown path keeps the report's verdict")
    func offlineReportClearsWhenPathReturns() {
        let offline = report([.failed(.offline), .failed(.offline)])
        #expect(notice(offline, network: nil) == .offline)
        #expect(notice(offline, network: true) == nil)
    }

    @Test("A source reached after the report started hides it, whichever result arrived last")
    func reachedLater() {
        let failed = report([.failed(.transient("boom")), .failed(.forbidden)])
        #expect(notice(failed, reached: start.addingTimeInterval(-60)) == .couldNotRefresh)
        #expect(notice(failed, reached: start.addingTimeInterval(1)) == nil)
    }

    @Test("Removing the last failing source clears the notice")
    func failingSourcesRemoved() {
        let failed = report([.failed(.transient("boom")), .failed(.forbidden), .skippedPaused])
        #expect(notice(failed, sources: ["s1", "s2"]) == .couldNotRefresh)
        #expect(notice(failed, sources: ["s2"]) == nil)
    }

    @Test("Nothing while a refresh runs")
    func refreshing() {
        #expect(notice(report([.failed(.forbidden)]), refreshing: true) == nil)
        #expect(notice(nil, refreshing: true, network: false) == nil)
    }
}

/// The same rules through `AppModel`, with an in-memory library, a stub transport and a stub network path.
@Suite("AppModel refresh notice")
@MainActor
struct AppModelRefreshNoticeTests {
    @Test("Dead domain while online: could not refresh; reaching a source later or removing it clears it; path drives offline")
    func endToEnd() async throws {
        let store = try await GwydionStore.openInMemory()
        let path = StubNetworkPath()
        let http = StubHTTP { url in throw GwydionError.hostNotFound(url.host ?? "") }
        let model = AppModel(store: store, httpClient: http, networkPath: path)
        let dead = Source(id: "dead", feedURL: URL(string: "https://gone.example/feed.xml")!, title: "Gone")
        try await store.upsertSource(dead)
        path.send(true)
        await model.bootstrap()
        try await waitUntil { model.isNetworkAvailable == true }

        await model.refresh()
        #expect(model.lastReport?.failures.first?.outcome == .failed(.hostNotFound("gone.example")))
        #expect(model.refreshNotice == .couldNotRefresh, "A dead domain is not 'offline'")

        // The path drops: offline, whatever the report says; and it clears by itself when the path returns.
        path.send(false)
        try await waitUntil { model.refreshNotice == .offline }
        path.send(true)
        try await waitUntil { model.refreshNotice == .couldNotRefresh }

        // A second source is reached after that refresh started (e.g. added meanwhile): the old report is stale.
        let working = Source(id: "working", feedURL: URL(string: "https://example.org/feed.xml")!, title: "Working")
        try await store.upsertSource(working)
        _ = try await store.ingest(items: [], cursor: nil, sourceID: working.id, fetchedAt: Date().addingTimeInterval(1))
        await model.reload()
        #expect(model.refreshNotice == nil)

        // Removing the last failing source clears it too (reached time aside: remove the working one first).
        await model.remove(working)
        #expect(model.refreshNotice == .couldNotRefresh)
        await model.remove(dead)
        #expect(model.refreshNotice == nil)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

/// A network path the test drives.
private final class StubNetworkPath: NetworkPathObserving, @unchecked Sendable {
    private let stream: AsyncStream<Bool>
    private let continuation: AsyncStream<Bool>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    }

    func send(_ available: Bool) { continuation.yield(available) }
    func pathUpdates() -> AsyncStream<Bool> { stream }
}

private struct StubHTTP: HTTPClient {
    let handler: @Sendable (URL) throws -> HTTPResponse
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse { try handler(request.url) }
}
