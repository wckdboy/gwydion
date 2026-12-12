import Foundation
import Testing
import GwydionCore
import GwydionStorage
import GwydionConnectors

/// Integration tests for `FeedRefreshCoordinator` against the real in-memory store. They live in
/// this target because it is the only test target that links both GwydionConnectors and
/// GwydionStorage.
@Suite("FeedRefreshCoordinator")
struct FeedRefreshCoordinatorTests {
    private static func page(_ sourceID: String, _ ids: [String], etag: String? = nil, at date: Date = t0) -> FetchPage {
        FetchPage(
            items: ids.map { makeItem(sourceID: sourceID, "\(sourceID)-\($0)", publishedAt: date, ingestedAt: date) },
            nextCursor: FetchCursor(sourceID: sourceID, etag: etag)
        )
    }

    private func coordinator(
        store: GwydionStore,
        clock: any Clock,
        connectors: [String: StubConnector],
        maxConcurrentSources: Int = 4,
        pageSize: Int = 200
    ) -> FeedRefreshCoordinator {
        FeedRefreshCoordinator(
            sources: store,
            items: store,
            connectorFor: { source in connectors[source.id] },
            clock: clock,
            maxConcurrentSources: maxConcurrentSources,
            pageSize: pageSize
        )
    }

    @Test("Healthy sources ingest even when another source throws; paused sources are skipped")
    func failureIsolation() async throws {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b"), makeSource("p", isPaused: true)])
        let a = StubConnector { request, _ in Self.page(request.source.id, ["1", "2"], etag: "ea") }
        let b = StubConnector { _, _ in throw GwydionError.transient("boom") }
        let p = StubConnector { request, _ in Self.page(request.source.id, ["1"]) }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["a": a, "b": b, "p": p], pageSize: 25)

        let report = await sut.refreshAll()

        #expect(report.results.map(\.sourceID) == ["a", "b", "p"])
        #expect(report.results[0].outcome == .updated(IngestSummary(sourceID: "a", insertedCount: 2, updatedCount: 0, totalProcessed: 2)))
        #expect(report.results[1].outcome == .failed(.transient("boom")))
        #expect(report.results[2].outcome == .skippedPaused)
        #expect(report.isPartialSuccess)
        #expect(report.insertedCount == 2)
        #expect(report.failures.map(\.sourceID) == ["b"])

        #expect(p.callCount == 0, "paused sources must not be fetched")
        #expect(a.requests.first?.pageSize == 25)
        #expect(try await store.listItems(sourceID: "a", limit: 10, offset: 0).count == 2)
        #expect(try await store.cursor(forSourceID: "a")?.etag == "ea")
        let failed = try #require(try await store.source(id: "b"))
        #expect(failed.health == .failed)
        #expect(failed.lastErrorMessage?.contains("boom") == true)
        #expect(try await store.source(id: "a")?.health == .healthy)
    }

    @Test("429 marks the source rateLimited, keeps validators, and defers until Retry-After elapses")
    func rateLimiting() async throws {
        let store = try await makeStore(sources: [makeSource("b")])
        let clock = MutableClock(t0)
        let b = StubConnector { request, call in
            switch call {
            case 1: return Self.page(request.source.id, ["1"], etag: "eb1")
            case 2: throw GwydionError.rateLimited(retryAfter: 600)
            default: return Self.page(request.source.id, ["2"], etag: "eb2")
            }
        }
        let sut = coordinator(store: store, clock: clock, connectors: ["b": b])

        _ = await sut.refreshAll()
        clock.advance(by: 10)
        let limited = await sut.refreshAll()
        let rateLimitedAt = clock.now()
        #expect(limited.results.first?.outcome == .failed(.rateLimited(retryAfter: 600)))
        #expect(try await store.source(id: "b")?.health == .rateLimited)
        let cursor = try #require(try await store.cursor(forSourceID: "b"))
        #expect(cursor.retryAfter == rateLimitedAt.addingTimeInterval(600))
        #expect(cursor.etag == "eb1", "deferring must not discard the conditional-GET validator")

        clock.advance(by: 60)
        let deferred = await sut.refreshAll()
        #expect(deferred.results.first?.outcome == .deferred(until: rateLimitedAt.addingTimeInterval(600)))
        #expect(b.callCount == 2, "no network work while deferred")
        let single = await sut.refresh(sourceID: "b")
        #expect(single?.outcome == .deferred(until: rateLimitedAt.addingTimeInterval(600)))
        #expect(b.callCount == 2)

        clock.advance(by: 600)
        let resumed = await sut.refreshAll()
        guard case .updated = resumed.results.first?.outcome else {
            Issue.record("Expected refresh to resume after Retry-After, got \(String(describing: resumed.results.first?.outcome))")
            return
        }
        #expect(b.callCount == 3)
        #expect(b.requests.last?.cursor?.etag == "eb1", "resumed fetch sends the stored validator")
        let after = try #require(try await store.cursor(forSourceID: "b"))
        #expect(after.retryAfter == nil)
        #expect(after.etag == "eb2")
        #expect(try await store.source(id: "b")?.health == .healthy)
    }

    @Test("429 without Retry-After backs off for a default 15 minutes")
    func defaultBackoff() async throws {
        let store = try await makeStore(sources: [makeSource("b")])
        let b = StubConnector { _, _ in throw GwydionError.rateLimited(retryAfter: nil) }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["b": b])
        _ = await sut.refreshAll()
        #expect(try await store.cursor(forSourceID: "b")?.retryAfter == t0.addingTimeInterval(15 * 60))
    }

    @Test("401 and 403 mark the source unauthorized", arguments: [GwydionError.unauthorized, .forbidden])
    func unauthorized(_ error: GwydionError) async throws {
        let store = try await makeStore(sources: [makeSource("u")])
        let u = StubConnector { _, _ in throw error }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["u": u])
        let report = await sut.refreshAll()
        #expect(report.results.first?.outcome == .failed(error))
        #expect(try await store.source(id: "u")?.health == .unauthorized)
        #expect(try await store.cursor(forSourceID: "u")?.retryAfter == nil)
        #expect(!report.isPartialSuccess, "all sources failing is a failure, not a partial success")
    }

    @Test("Concurrent refreshAll calls share one in-flight refresh and do not double-ingest")
    func concurrentRefreshAll() async throws {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b")])
        let a = StubConnector(delayNanoseconds: 150_000_000) { request, _ in Self.page(request.source.id, ["1", "2"]) }
        let b = StubConnector(delayNanoseconds: 150_000_000) { request, _ in Self.page(request.source.id, ["1"]) }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["a": a, "b": b])

        async let first = sut.refreshAll()
        async let second = sut.refreshAll()
        async let third = sut.refreshAll()
        let reports = await [first, second, third]

        #expect(a.callCount == 1)
        #expect(b.callCount == 1)
        #expect(reports[0] == reports[1])
        #expect(reports[1] == reports[2])
        #expect(reports[0].insertedCount == 3)
        #expect(try await store.listItems(sourceID: nil, limit: 50, offset: 0).count == 3)

        // A later refresh starts fresh work.
        _ = await sut.refreshAll()
        #expect(a.callCount == 2)
    }

    @Test("304 Not Modified records the cursor and ingests nothing")
    func notModified() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let a = StubConnector { request, _ in
            FetchPage(
                items: [makeItem(sourceID: request.source.id, "should-be-ignored")],
                nextCursor: FetchCursor(sourceID: request.source.id, etag: "\"same\""),
                notModified: true
            )
        }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["a": a])
        let report = await sut.refreshAll()
        #expect(report.results.first?.outcome == .notModified)
        #expect(try await store.listItems(sourceID: nil, limit: 10, offset: 0).isEmpty)
        #expect(try await store.cursor(forSourceID: "a")?.etag == "\"same\"")
        #expect(try await store.source(id: "a")?.lastFetchedAt == t0)
    }

    @Test("A page that fails to ingest leaves the cursor untouched and reports a storage failure")
    func ingestFailureKeepsCursor() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        _ = try await store.ingest(items: [], cursor: FetchCursor(sourceID: "a", etag: "old"), sourceID: "a", fetchedAt: t0)
        let a = StubConnector { _, _ in
            FetchPage(
                items: [makeItem(sourceID: "a", "ok"), makeItem(sourceID: "someone-else", "bad")],
                nextCursor: FetchCursor(sourceID: "a", etag: "new")
            )
        }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["a": a])
        let report = await sut.refreshAll()
        guard case .failed(.storage)? = report.results.first?.outcome else {
            Issue.record("Expected storage failure, got \(String(describing: report.results.first?.outcome))")
            return
        }
        #expect(try await store.cursor(forSourceID: "a")?.etag == "old")
        #expect(try await store.listItems(sourceID: nil, limit: 10, offset: 0).isEmpty)
        #expect(try await store.source(id: "a")?.health == .failed)
    }

    @Test("Sources without a connector are reported unsupported, never faked")
    func unsupported() async throws {
        let store = try await makeStore(sources: [makeSource("x")])
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: [:])
        let report = await sut.refreshAll()
        #expect(report.results.first?.outcome == .unsupported)
        #expect(try await store.source(id: "x")?.health == .healthy)
    }

    @Test("Placeholder titles are replaced by the feed's resolved title; user titles are kept")
    func resolvedTitle() async throws {
        let placeholder = Source(id: "h", feedURL: URL(string: "https://h.example.com/feed")!, title: "h.example.com")
        let named = makeSource("n", title: "My Name")
        let store = try await makeStore(sources: [placeholder, named])
        let connector = StubConnector { request, _ in
            FetchPage(items: [], nextCursor: nil, resolvedSourceTitle: "  Resolved Title  ", resolvedSiteURL: URL(string: "https://site.example.com/"))
        }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["h": connector, "n": connector])
        _ = await sut.refreshAll()
        let renamed = try #require(try await store.source(id: "h"))
        #expect(renamed.title == "Resolved Title")
        #expect(renamed.siteURL?.absoluteString == "https://site.example.com/")
        #expect(try await store.source(id: "n")?.title == "My Name")
    }

    @Test("refresh(sourceID:) refreshes one source and returns nil for unknown IDs")
    func singleRefresh() async throws {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b")])
        let a = StubConnector { request, _ in Self.page(request.source.id, ["1"]) }
        let b = StubConnector { request, _ in Self.page(request.source.id, ["1"]) }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["a": a, "b": b])
        let result = await sut.refresh(sourceID: "a")
        #expect(result?.sourceTitle == "Source a")
        #expect(a.callCount == 1)
        #expect(b.callCount == 0)
        #expect(await sut.refresh(sourceID: "missing") == nil)
    }

    @Test("Bounded concurrency still refreshes every source and reports in source order")
    func boundedConcurrency() async throws {
        let sources = (0..<6).map { makeSource("s\($0)") }
        let store = try await makeStore(sources: sources)
        var connectors: [String: StubConnector] = [:]
        for source in sources {
            connectors[source.id] = StubConnector(delayNanoseconds: 5_000_000) { request, _ in Self.page(request.source.id, ["1"]) }
        }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: connectors, maxConcurrentSources: 2)
        let report = await sut.refreshAll()
        #expect(report.results.map(\.sourceID) == sources.map(\.id))
        #expect(report.insertedCount == 6)
        #expect(connectors.values.allSatisfy { $0.callCount == 1 })
    }

    @Test("Refreshing the demo bundle ingests every demo item")
    func demoBundle() async throws {
        let bundle = DemoFeedFixtures.makeBundle(referenceDate: t0)
        let store = try await makeStore(sources: bundle.sources)
        let demo = DemoFeedConnector(bundle: bundle)
        let sut = FeedRefreshCoordinator(sources: store, items: store, connectorFor: { _ in demo }, clock: FixedClock(date: t0))
        let report = await sut.refreshAll()
        let expected = bundle.itemsBySourceID.values.reduce(0) { $0 + $1.count }
        #expect(report.failures.isEmpty)
        #expect(report.insertedCount == expected)
        #expect(try await store.search(SearchQuery(text: "FTS5")).isEmpty == false)
    }
    @Test("Cancelling the caller stops a hanging refresh promptly and leaves source health alone")
    func cancellationReachesTheSharedRun() async throws {
        let store = try await makeStore(sources: [makeSource("slow")])
        // Hangs for a minute unless cancelled (Task.sleep throws on cancellation, as URLSession's async API does).
        let slow = StubConnector(delayNanoseconds: 60_000_000_000) { request, _ in Self.page(request.source.id, ["1"]) }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["slow": slow])

        let started = ContinuousClock.now
        let caller = Task { await sut.refreshAll(reason: .background) }
        while slow.callCount == 0 { await Task.yield() }
        caller.cancel()
        let report = await caller.value

        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(report.wasCancelled)
        #expect(report.insertedCount == 0)
        let source = try #require(try await store.source(id: "slow"))
        #expect(source.health != .failed, "a cancelled run must not mark the source as failing")
        #expect(source.lastErrorMessage == nil)

        // The next refresh starts a fresh run instead of joining the cancelled one.
        let fast = StubConnector { request, _ in Self.page(request.source.id, ["1"]) }
        let next = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["slow": fast])
        let fresh = await next.refreshAll()
        #expect(!fresh.wasCancelled)
        #expect(fresh.insertedCount == 1)
    }

    @Test("A refresh another caller is still waiting on keeps running when one caller is cancelled")
    func sharedRunSurvivesOneCancelledCaller() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let a = StubConnector(delayNanoseconds: 200_000_000) { request, _ in Self.page(request.source.id, ["1"]) }
        let sut = coordinator(store: store, clock: FixedClock(date: t0), connectors: ["a": a])

        let first = Task { await sut.refreshAll() }
        while a.callCount == 0 { await Task.yield() }
        let second = Task { await sut.refreshAll() }
        // Give the second caller time to join the shared run before the first is cancelled.
        try await Task.sleep(for: .milliseconds(50))
        first.cancel()
        let report = await second.value
        _ = await first.value

        #expect(!report.wasCancelled)
        #expect(report.insertedCount == 1)
        #expect(a.callCount == 1)
    }
}
