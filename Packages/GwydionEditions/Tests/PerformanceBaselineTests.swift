import Foundation
import Testing
import GwydionConnectors
import GwydionCore
import GwydionEditions
import GwydionNetworking
import GwydionStorage

// Opt-in performance baseline (issues #10 and #51, GWYDION.md §13). Disabled unless GWYDION_PERF=1 so
// the normal test run stays fast. Run via `scripts/perf_baseline.sh` (release build). Synthetic,
// deterministic fixtures only (`PerformanceSupport.swift`). Results are printed as `PERF key=value`
// and, if GWYDION_PERF_OUT is set, merged into that JSON file.

@Suite("Performance baseline", .serialized, .enabled(if: perfEnabled))
struct PerformanceBaselineTests {
    /// Smart filter rules for the "edition with filters" measurement: keyword rules in every scope plus
    /// the structural rules, roughly what a heavy user might have.
    static let filterRules: FilterRuleSet = {
        let scopes: [KeywordScope] = [.any, .title, .text, .author, .sourceTitle]
        var rules: [SmartFilterRule] = (0..<20).map { i in
            SmartFilterRule(
                id: "kw\(i)",
                action: [.label, .collapse, .moveToFiltered][i % 3],
                condition: .keywords(KeywordCondition(
                    keywords: ["nomatch\(i)", Corpus.vocabulary[(i * 37) % Corpus.vocabulary.count]],
                    scope: scopes[i % scopes.count],
                    match: i % 4 == 0 ? .substring : .wholeWord,
                    ignoresDiacritics: i % 5 != 0
                ))
            )
        }
        rules += [
            SmartFilterRule(id: "dup", condition: .duplicates(matchTitles: true)),
            SmartFilterRule(id: "repost", action: .collapse, condition: .reposts),
            SmartFilterRule(id: "short", condition: .shortPosts(minimumCharacters: 50, exemptMedia: true)),
            SmartFilterRule(id: "link", action: .label, condition: .linkOnly),
            SmartFilterRule(id: "src", condition: .mutedSource(sourceID: "src7")),
            SmartFilterRule(id: "au", condition: .mutedAuthor(name: "Author 5", sourceID: nil)),
        ]
        return FilterRuleSet(rules: rules)
    }()

    @Test func library50k() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let clock = ContinuousClock()
        var results: [String: Double] = [:]

        // Cold open of a new library: create the file and run every migration.
        var counter = 0
        let openNew = try await sampleMilliseconds(5) {
            counter += 1
            _ = try await GwydionStore.open(path: directory.appendingPathComponent("new\(counter).sqlite").path)
        }
        results["open_new_library_p50_ms"] = percentile(openNew, 0.5)

        // The 50k library is built at schema v8 (the last shipped-to-TestFlight schema before #51), so
        // the upgrade to the latest schema can be timed on realistic data.
        let path = directory.appendingPathComponent("perf.sqlite").path
        let database = try SQLiteDatabase(path: path)
        try await GwydionMigrations.apply(to: database, migrations: GwydionMigrations.all.filter { $0.version <= 8 })
        var store = GwydionStore(database: database)
        var rng = SeededRNG(state: 42)
        let now = Date()
        let sourceCount = 50, perSource = 1000, batch = 200
        let ingestStart = clock.now
        for s in 0..<sourceCount {
            let source = Source(id: "src\(s)", feedURL: URL(string: "https://feed\(s).example/rss")!, title: "Source \(s)")
            try await store.upsertSource(source)
            for chunk in stride(from: 0, to: perSource, by: batch) {
                let items = (chunk..<(chunk + batch)).map { i in
                    PerfFixture.item(sourceID: source.id, index: i, published: now.addingTimeInterval(-Double(s * perSource + i) * 37), rng: &rng)
                }
                _ = try await store.ingest(items: items, cursor: nil, sourceID: source.id, fetchedAt: now)
            }
        }
        let total = sourceCount * perSource
        results["items"] = Double(total)
        results["ingest_total_ms"] = milliseconds(clock.now - ingestStart)

        let migrateStart = clock.now
        try await GwydionMigrations.apply(to: database)
        results["migrate_v8_to_latest_50k_ms"] = milliseconds(clock.now - migrateStart)

        // Re-open the existing library (what a cold launch does before the first query).
        let reopen = try await sampleMilliseconds(5) {
            let reopened = try await GwydionStore.open(path: path)
            _ = try await reopened.listSources()
        }
        results["open_existing_50k_p50_ms"] = percentile(reopen, 0.5)
        store = try await GwydionStore.open(path: path)

        let queries = ["signal", "harbor lattice", "meridianscape", "term42", "term1599", "edition reader",
                       "quartz ember fjord", "cip", "obsidian prism", "zenithward", "C++ \"quoted\"", "nebula*"]
        var searchSamples: [Double] = []
        for _ in 0..<5 {
            for query in queries {
                let start = clock.now
                _ = try await store.search(SearchQuery(text: query, limit: 50))
                searchSamples.append(milliseconds(clock.now - start))
            }
        }
        results["search_first_page_p50_ms"] = percentile(searchSamples, 0.5)
        results["search_first_page_p95_ms"] = percentile(searchSamples, 0.95)
        results["search_samples"] = Double(searchSamples.count)

        let listAll = try await sampleMilliseconds(10) { _ = try await store.listItems(sourceID: nil, limit: 500, offset: 0) }
        results["list_items_500_p50_ms"] = percentile(listAll, 0.5)

        let engine = EditionEngine(items: store, editions: store, sources: store, clock: FixedClock(date: now))
        /// Reading the active edition and marking entries read: what every read/skip in the UI does.
        func measureActiveEdition(_ suffix: String) async throws {
            let edition = try #require(try await engine.current())
            results["edition_entries\(suffix)"] = Double(edition.entries.count)
            let current = try await sampleMilliseconds(10) { _ = try await engine.current() }
            results["edition_current\(suffix)_p50_ms"] = percentile(current, 0.5)
            var entryIndex = 0
            let marks = try await sampleMilliseconds(10) {
                let entry = edition.visibleEntries[entryIndex % edition.visibleEntries.count]
                entryIndex += 1
                _ = try await engine.setState(.read, itemID: entry.itemID)
            }
            results["edition_mark_read\(suffix)_p50_ms"] = percentile(marks, 0.5)
        }
        let plain = try await sampleMilliseconds(5) {
            _ = try await engine.startNewEdition(policy: EditionPolicy(readingWindow: 7 * 86_400, itemBudget: 50))
        }
        results["edition_build_p50_ms"] = percentile(plain, 0.5)
        try await measureActiveEdition("")
        // Keyword rules that match common words move thousands of entries to Filtered: the heavy case.
        let filtered = try await sampleMilliseconds(5) {
            _ = try await engine.startNewEdition(policy: EditionPolicy(readingWindow: 7 * 86_400, itemBudget: 50, ruleSet: Self.filterRules))
        }
        results["edition_build_filters_p50_ms"] = percentile(filtered, 0.5)
        try await measureActiveEdition("_filtered")
        let arrivals = try await sampleMilliseconds(10) { _ = try await engine.newArrivalsCount() }
        results["new_arrivals_count_p50_ms"] = percentile(arrivals, 0.5)

        #expect(results["search_first_page_p95_ms"]! <= 200, "GWYDION.md §13 target: search first page <= 200 ms p95 on a 50k-item fixture")
        try recordPerfResults(results)
    }

    // MARK: - Parsing

    private static func rss(items: Int, rng: inout SeededRNG) -> Data {
        var xml = #"<?xml version="1.0" encoding="UTF-8"?><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>Perf</title><link>https://perf.example/</link>"#
        for i in 0..<items {
            let paragraphs = (0..<6).map { _ in "<p>\(Corpus.sentence(&rng, words: 60))</p>" }.joined()
            xml += "<item><title>\(Corpus.sentence(&rng, words: 7))</title><link>https://perf.example/\(i)</link><guid>perf-\(i)</guid>"
            xml += "<pubDate>Thu, 10 Dec 2026 09:\(String(format: "%02d", i % 60)):00 +0000</pubDate>"
            xml += "<content:encoded><![CDATA[\(paragraphs)<img src=\"https://perf.example/p.gif\" width=\"1\" height=\"1\">]]></content:encoded></item>"
        }
        xml += "</channel></rss>"
        return Data(xml.utf8)
    }

    private static func jsonFeed(items: Int, rng: inout SeededRNG) throws -> Data {
        let entries: [[String: Any]] = (0..<items).map { i in
            let paragraphs = (0..<6).map { _ in "<p>\(Corpus.sentence(&rng, words: 60))</p>" }.joined()
            return [
                "id": "perf-\(i)",
                "url": "https://perf.example/\(i)",
                "title": Corpus.sentence(&rng, words: 7),
                "content_html": paragraphs + "<img src=\"https://perf.example/\(i).jpg\" width=\"1200\" height=\"800\">",
                "date_published": "2026-12-10T09:\(String(format: "%02d", i % 60)):00Z",
                "authors": [["name": "Author \(i % 13)"]],
                "image": "https://perf.example/\(i)-lead.jpg",
            ]
        }
        let document: [String: Any] = [
            "version": "https://jsonfeed.org/version/1.1",
            "title": "Perf",
            "home_page_url": "https://perf.example/",
            "items": entries,
        ]
        return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    }

    private static func timeParse(_ data: Data, samples: Int = 7) throws -> [Double] {
        let clock = ContinuousClock()
        var result: [Double] = []
        for _ in 0..<samples {
            let start = clock.now
            let parsed = try SyndicationParser.parse(
                data: data, sourceID: "perf", feedURL: URL(string: "https://perf.example/feed")!, ingestedAt: Date(), maxItems: 500
            )
            result.append(milliseconds(clock.now - start))
            #expect(parsed.items.count == 500)
        }
        return result
    }

    @Test func parse500ItemFeeds() async throws {
        var rng = SeededRNG(state: 7)
        let rss = Self.rss(items: 500, rng: &rng)
        let rssSamples = try Self.timeParse(rss)
        var rng2 = SeededRNG(state: 7)
        let json = try Self.jsonFeed(items: 500, rng: &rng2)
        let jsonSamples = try Self.timeParse(json)
        try recordPerfResults([
            "parse_500_bytes": Double(rss.count),
            "parse_500_p50_ms": percentile(rssSamples, 0.5),
            "parse_500_max_ms": rssSamples.max() ?? 0,
            "parse_json_500_bytes": Double(json.count),
            "parse_json_500_p50_ms": percentile(jsonSamples, 0.5),
            "parse_json_500_max_ms": jsonSamples.max() ?? 0,
        ])
    }

    // MARK: - Refresh

    /// 50 RSS sources of 100 items each through the real `OpenFeedConnector`, parser and store; only HTTP is
    /// stubbed. The first refresh inserts 5,000 items, the second sees the same feeds again (no validators).
    @Test func refresh50Sources() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await GwydionStore.open(path: directory.appendingPathComponent("refresh.sqlite").path)
        var feeds: [String: Data] = [:]
        var rng = SeededRNG(state: 99)
        for s in 0..<50 {
            let url = "https://feed\(s).example/rss"
            feeds[url] = Self.rss(items: 100, rng: &rng)
            try await store.upsertSource(Source(id: "src\(s)", feedURL: URL(string: url)!, title: "Source \(s)", provider: .rss))
        }
        let http = PerfStubHTTPClient(feeds: feeds)
        let connector = OpenFeedConnector(httpClient: http)
        let coordinator = FeedRefreshCoordinator(sources: store, items: store, connectorFor: { _ in connector })
        let clock = ContinuousClock()
        var start = clock.now
        let first = await coordinator.refreshAll(reason: .manualRefresh)
        let firstMs = milliseconds(clock.now - start)
        #expect(first.insertedCount == 5_000)
        start = clock.now
        _ = await coordinator.refreshAll(reason: .manualRefresh)
        let secondMs = milliseconds(clock.now - start)
        try recordPerfResults(["refresh_50_sources_first_ms": firstMs, "refresh_50_sources_unchanged_ms": secondMs])
    }
}

/// Serves fixed feed bodies by URL. Never touches the network.
private struct PerfStubHTTPClient: HTTPClient {
    let feeds: [String: Data]
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard let body = feeds[request.url.absoluteString] else { throw GwydionError.notFound(request.url.absoluteString) }
        return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/rss+xml"], body: body, finalURL: request.url)
    }
}
