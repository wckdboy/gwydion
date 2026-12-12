import Foundation
import Synchronization
import Testing
import GwydionConnectors
import GwydionCore
import GwydionNetworking
import GwydionStorage
@testable import GwydionFeatures

/// "Refresh in the background" (issue #54): when a background run may fetch, and that it never touches the
/// active edition.
@Suite("Background refresh policy")
struct BackgroundRefreshPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func conditions(
        enabled: Bool = true,
        lowPower: Bool = false,
        lowData: Bool = false,
        network: Bool? = true,
        sources: Int = 3,
        lastRefresh: Date? = nil
    ) -> BackgroundRefreshConditions {
        BackgroundRefreshConditions(
            isEnabled: enabled,
            isLowPowerMode: lowPower,
            isLowDataMode: lowData,
            isNetworkAvailable: network,
            fetchableSourceCount: sources,
            lastRefresh: lastRefresh,
            now: now
        )
    }

    @Test("Refreshes when on, online, with sources and nothing fetched in the last hour")
    func refreshes() {
        #expect(BackgroundRefreshPolicy.decide(conditions()) == .refresh)
        #expect(BackgroundRefreshPolicy.decide(conditions(lastRefresh: now.addingTimeInterval(-3_601))) == .refresh)
        // A path that could not be read in time is not treated as offline; the fetch itself reports failures.
        #expect(BackgroundRefreshPolicy.decide(conditions(network: nil)) == .refresh)
    }

    @Test("Skips when off, in Low Power Mode, in Low Data Mode, offline, with nothing to fetch, or just refreshed")
    func skips() {
        #expect(BackgroundRefreshPolicy.decide(conditions(enabled: false)) == .skip(.disabled))
        #expect(BackgroundRefreshPolicy.decide(conditions(lowPower: true)) == .skip(.lowPowerMode))
        #expect(BackgroundRefreshPolicy.decide(conditions(lowData: true)) == .skip(.lowDataMode))
        #expect(BackgroundRefreshPolicy.decide(conditions(network: false)) == .skip(.offline))
        #expect(BackgroundRefreshPolicy.decide(conditions(sources: 0)) == .skip(.nothingToFetch))
        #expect(BackgroundRefreshPolicy.decide(conditions(lastRefresh: now.addingTimeInterval(-600))) == .skip(.refreshedRecently))
        // Off wins over everything else.
        #expect(BackgroundRefreshPolicy.decide(conditions(enabled: false, lowPower: true, network: false)) == .skip(.disabled))
    }

    @Test("Only asks iOS for runs while the setting is on, at most hourly")
    func scheduling() {
        #expect(BackgroundRefreshPolicy.shouldSchedule(isEnabled: true))
        #expect(!BackgroundRefreshPolicy.shouldSchedule(isEnabled: false))
        #expect(BackgroundRefreshPolicy.earliestNextRun(after: now) == now.addingTimeInterval(3_600))
    }

    @Test("Paused, demo and switched-off sources are not counted as fetchable")
    func fetchableSources() {
        let sources = [
            Source(id: "a", feedURL: URL(string: "https://example.com/feed.xml")!, title: "A", groupName: "General", provider: .rss),
            Source(id: "b", feedURL: URL(string: "https://example.org/feed.xml")!, title: "B", groupName: "General", provider: .rss, isPaused: true),
            Source(id: "c", feedURL: URL(string: "https://demo.invalid/c")!, title: "C", groupName: "General", provider: .demo),
            Source(id: "d", feedURL: URL(string: "https://lobste.rs/t/swift.rss")!, title: "D", groupName: "General", provider: .rss),
        ]
        #expect(BackgroundRefreshPolicy.fetchableSources(sources, availability: ProviderAvailability(youTubeEnabled: false)).map(\.id) == ["a"])
        #expect(BackgroundRefreshPolicy.fetchableSources(sources, availability: ProviderAvailability(youTubeEnabled: false, robotsOptIns: [.lobsters])).map(\.id) == ["a", "d"])
    }
}

@Suite("Background refresh in the app model", .serialized)
@MainActor
struct BackgroundRefreshModelTests {
    private func model(enabled: Bool = true) async throws -> (AppModel, CountingHTTP) {
        let preferences = ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.tests.background.\(UUID().uuidString)")!)
        preferences.backgroundRefreshEnabled = enabled
        let http = CountingHTTP()
        return (AppModel(store: try await GwydionStore.openInMemory(), httpClient: http, preferences: preferences), http)
    }

    private let online = NetworkPathSnapshot.Reading(isAvailable: true, isConstrained: false)

    @Test("A background run fetches new items but the active edition stays the same snapshot")
    func neverChangesTheActiveEdition() async throws {
        let (model, http) = try await model()
        await model.loadDemo()
        await model.startNewEdition()
        let before = try #require(model.edition)
        // A real feed source, added the way OPML import adds one (without its first fetch).
        try await model.store.upsertSource(Source(
            id: "s-example",
            feedURL: URL(string: "https://example.com/feed.xml")!,
            title: "Example",
            groupName: "General",
            provider: .rss
        ))
        let decision = await model.performBackgroundRefresh(isLowPowerMode: false, path: online)
        #expect(decision == .refresh)
        #expect(http.count > 0)
        let after = try #require(model.edition)
        #expect(after.edition.id == before.edition.id)
        #expect(after.entries.map(\.itemID) == before.entries.map(\.itemID))
        #expect(model.allItems.contains { $0.sourceID == "s-example" })
        #expect(model.newArrivals > 0)
    }

    @Test("Off, Low Power Mode and Low Data Mode make no request")
    func skipsWithoutRequests() async throws {
        let (off, offHTTP) = try await model(enabled: false)
        try await off.store.upsertSource(Source(id: "s", feedURL: URL(string: "https://example.com/feed.xml")!, title: "E", groupName: "General", provider: .rss))
        #expect(await off.performBackgroundRefresh(isLowPowerMode: false, path: online) == .skip(.disabled))
        #expect(offHTTP.count == 0)

        let (on, onHTTP) = try await model()
        try await on.store.upsertSource(Source(id: "s", feedURL: URL(string: "https://example.com/feed.xml")!, title: "E", groupName: "General", provider: .rss))
        #expect(await on.performBackgroundRefresh(isLowPowerMode: true, path: online) == .skip(.lowPowerMode))
        #expect(await on.performBackgroundRefresh(isLowPowerMode: false, path: .init(isAvailable: true, isConstrained: true)) == .skip(.lowDataMode))
        #expect(onHTTP.count == 0)
    }

    @Test("When iOS ends a background run, a hanging fetch stops at once and the last report is kept")
    func expiryCancelsTheRun() async throws {
        let preferences = ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.tests.background.\(UUID().uuidString)")!)
        preferences.backgroundRefreshEnabled = true
        let http = HangingHTTP()
        let model = AppModel(store: try await GwydionStore.openInMemory(), httpClient: http, preferences: preferences)
        try await model.store.upsertSource(Source(id: "s", feedURL: URL(string: "https://example.com/feed.xml")!, title: "E", groupName: "General", provider: .rss))
        // A first, failed refresh leaves a report (failures do not count as a recent fetch, so the run below goes ahead).
        http.failNext()
        await model.refresh()
        let before = try #require(model.lastReport)
        let noticeBefore = model.refreshNotice

        let started = ContinuousClock.now
        // SwiftUI's `.backgroundTask` cancels its closure's task when iOS expires the run.
        let run = Task { await model.performBackgroundRefresh(isLowPowerMode: false, path: online) }
        while http.hanging == 0 { try await Task.sleep(for: .milliseconds(5)) }
        run.cancel()
        _ = await run.value

        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(model.lastReport == before)
        #expect(model.refreshNotice == noticeBefore)
        #expect(!model.isRefreshing)
    }
}

/// Fails the next request with a server error, or hangs for a minute (until the request's task is cancelled,
/// as URLSession's async API does).
private final class HangingHTTP: HTTPClient, Sendable {
    private let state = Mutex((failNext: false, hanging: 0))
    var hanging: Int { state.withLock { $0.hanging } }

    func failNext() { state.withLock { $0.failNext = true } }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        let fail = state.withLock { state in
            defer { state.failNext = false }
            if !state.failNext { state.hanging += 1 }
            return state.failNext
        }
        if fail {
            return HTTPResponse(statusCode: 503, headers: [:], body: Data(), finalURL: request.url)
        }
        try await Task.sleep(for: .seconds(60))
        return HTTPResponse(statusCode: 503, headers: [:], body: Data(), finalURL: request.url)
    }
}

private final class CountingHTTP: HTTPClient, Sendable {
    private let requests = Mutex(0)
    var count: Int { requests.withLock { $0 } }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0 += 1 }
        let body = """
        <?xml version="1.0"?><rss version="2.0"><channel><title>Example</title><link>https://example.com/</link>
        <item><title>Fresh</title><link>https://example.com/fresh</link><guid>fresh</guid></item></channel></rss>
        """
        return HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8), finalURL: request.url)
    }
}
