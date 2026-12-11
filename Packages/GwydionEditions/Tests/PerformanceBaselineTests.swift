import Foundation
import Testing
import GwydionConnectors
import GwydionCore
import GwydionEditions
import GwydionStorage

// Opt-in performance baseline (issue #10, GWYDION.md §13). Disabled unless GWYDION_PERF=1 so the
// normal test run stays fast. Run via `scripts/perf_baseline.sh` (release build). Synthetic,
// deterministic fixtures only. Results are printed and, if GWYDION_PERF_OUT is set, written as JSON.

private let perfEnabled = ProcessInfo.processInfo.environment["GWYDION_PERF"] == "1"

/// SplitMix64: deterministic across runs and machines.
private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private enum Corpus {
    static let vocabulary: [String] = {
        let roots = ["signal", "harbor", "lattice", "meridian", "quartz", "ember", "fjord", "cipher", "orbit", "tundra",
                     "archive", "beacon", "canopy", "delta", "estuary", "filament", "glacier", "horizon", "isotope", "juniper",
                     "kelp", "lumen", "mosaic", "nebula", "obsidian", "prism", "quarry", "relay", "sextant", "tributary",
                     "umber", "vector", "willow", "xylem", "yarrow", "zenith", "compiler", "protocol", "edition", "reader"]
        let suffixes = ["", "s", "ing", "ed", "al", "ic", "ity", "ward", "scape", "craft"]
        return roots.flatMap { r in suffixes.map { r + $0 } } + (0..<1600).map { "term\($0)" }
    }()

    static func sentence(_ rng: inout SeededRNG, words: Int) -> String {
        (0..<words).map { _ in vocabulary[Int(rng.next() % UInt64(vocabulary.count))] }.joined(separator: " ")
    }
}

private func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    let index = min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))
    return sorted[index]
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private actor Results {
    var values: [String: Double] = [:]
    func set(_ key: String, _ value: Double) { values[key] = value }
}

@Suite("Performance baseline", .serialized, .enabled(if: perfEnabled))
struct PerformanceBaselineTests {
    fileprivate static let results = Results()

    @Test func searchOn50kItemsAndEditionBuild() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await GwydionStore.open(path: directory.appendingPathComponent("perf.sqlite").path)
        let clock = ContinuousClock()
        var rng = SeededRNG(state: 42)
        let now = Date()

        let sourceCount = 50, perSource = 1000, batch = 200
        let ingestStart = clock.now
        for s in 0..<sourceCount {
            let source = Source(id: "src\(s)", feedURL: URL(string: "https://feed\(s).example/rss")!, title: "Source \(s)")
            try await store.upsertSource(source)
            for chunk in stride(from: 0, to: perSource, by: batch) {
                let items = (chunk..<(chunk + batch)).map { i -> FeedItem in
                    let title = Corpus.sentence(&rng, words: 8)
                    let body = Corpus.sentence(&rng, words: 180)
                    let published = now.addingTimeInterval(-Double(s * perSource + i) * 37)
                    return FeedItem(
                        id: ContentHasher.stableItemID(sourceID: source.id, externalID: "e\(i)"),
                        sourceID: source.id, externalID: "e\(i)", author: "Author \(i % 97)",
                        publishedAt: published, ingestedAt: published, title: title,
                        summary: String(body.prefix(200)), sanitizedBody: body,
                        contentHash: ContentHasher.sha256Hex(body)
                    )
                }
                _ = try await store.ingest(items: items, cursor: nil, sourceID: source.id, fetchedAt: now)
            }
        }
        let ingestMs = milliseconds(clock.now - ingestStart)
        let total = sourceCount * perSource

        let queries = ["signal", "harbor lattice", "meridianscape", "term42", "term1599", "edition reader",
                       "quartz ember fjord", "cip", "obsidian prism", "zenithward", "C++ \"quoted\"", "nebula*"]
        var samples: [Double] = []
        for _ in 0..<5 {
            for query in queries {
                let start = clock.now
                _ = try await store.search(SearchQuery(text: query, limit: 50))
                samples.append(milliseconds(clock.now - start))
            }
        }

        let engine = EditionEngine(items: store, editions: store, clock: FixedClock(date: now))
        let editionStart = clock.now
        let edition = try await engine.startNewEdition(policy: EditionPolicy(readingWindow: 7 * 86_400, itemBudget: 50))
        let editionMs = milliseconds(clock.now - editionStart)

        let p50 = percentile(samples, 0.5), p95 = percentile(samples, 0.95)
        print("PERF items=\(total) ingest_ms=\(Int(ingestMs)) search_p50_ms=\(p50) search_p95_ms=\(p95) samples=\(samples.count) edition_build_ms=\(editionMs) edition_entries=\(edition.entries.count) omitted=\(edition.edition.omittedCount)")
        await Self.results.set("items", Double(total))
        await Self.results.set("ingest_total_ms", ingestMs)
        await Self.results.set("search_first_page_p50_ms", p50)
        await Self.results.set("search_first_page_p95_ms", p95)
        await Self.results.set("search_samples", Double(samples.count))
        await Self.results.set("edition_build_ms", editionMs)
        #expect(p95 <= 200, "GWYDION.md §13 target: search first page <= 200 ms p95 on a 50k-item fixture")
        try await writeResults()
    }

    @Test func parse500ItemFeed() async throws {
        var rng = SeededRNG(state: 7)
        var xml = #"<?xml version="1.0" encoding="UTF-8"?><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>Perf</title><link>https://perf.example/</link>"#
        for i in 0..<500 {
            let paragraphs = (0..<6).map { _ in "<p>\(Corpus.sentence(&rng, words: 60))</p>" }.joined()
            xml += "<item><title>\(Corpus.sentence(&rng, words: 7))</title><link>https://perf.example/\(i)</link><guid>perf-\(i)</guid>"
            xml += "<pubDate>Thu, 10 Dec 2026 09:\(String(format: "%02d", i % 60)):00 +0000</pubDate>"
            xml += "<content:encoded><![CDATA[\(paragraphs)<img src=\"https://perf.example/p.gif\" width=\"1\" height=\"1\">]]></content:encoded></item>"
        }
        xml += "</channel></rss>"
        let data = Data(xml.utf8)
        let clock = ContinuousClock()
        var samples: [Double] = []
        for _ in 0..<7 {
            let start = clock.now
            let parsed = try SyndicationParser.parse(
                data: data, sourceID: "perf", feedURL: URL(string: "https://perf.example/rss")!, ingestedAt: Date(), maxItems: 500
            )
            samples.append(milliseconds(clock.now - start))
            #expect(parsed.items.count == 500)
        }
        let p50 = percentile(samples, 0.5)
        print("PERF parse_500_items bytes=\(data.count) p50_ms=\(p50) max_ms=\(samples.max() ?? 0) samples=\(samples.count)")
        await Self.results.set("parse_500_bytes", Double(data.count))
        await Self.results.set("parse_500_p50_ms", p50)
        await Self.results.set("parse_500_max_ms", samples.max() ?? 0)
        try await writeResults()
    }

    private func writeResults() async throws {
        guard let path = ProcessInfo.processInfo.environment["GWYDION_PERF_OUT"], !path.isEmpty else { return }
        let values = await Self.results.values
        let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: path))
    }
}
