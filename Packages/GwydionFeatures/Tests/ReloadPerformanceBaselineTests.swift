import Foundation
import Synchronization
import Testing
import GwydionConnectors
import GwydionCore
import GwydionNetworking
import GwydionStorage
@testable import GwydionFeatures

// Opt-in benchmark of the app model's reload (issue #51): what Today shows after launch, a refresh, a new
// edition or a source change. Disabled unless GWYDION_PERF=1; `scripts/perf_baseline.sh` runs it in a release
// build. Synthetic, deterministic fixtures only.

private let perfEnabled = ProcessInfo.processInfo.environment["GWYDION_PERF"] == "1"

@MainActor
@Suite("Reload performance", .serialized, .enabled(if: perfEnabled))
struct ReloadPerformanceBaselineTests {
    private struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let words = (0..<2000).map { "word\($0)" }

    private static func sentence(_ rng: inout RNG, _ n: Int) -> String {
        (0..<n).map { _ in words[Int(rng.next() % UInt64(words.count))] }.joined(separator: " ")
    }

    /// `count` items over 50 sources; every third has a lead image, every twentieth a video.
    private static func seed(_ store: GwydionStore, count: Int, now: Date) async throws {
        var rng = RNG(state: 5)
        let perSource = count / 50
        for s in 0..<50 {
            let source = Source(id: "src\(s)", feedURL: URL(string: "https://feed\(s).example/rss")!, title: "Source \(s)")
            try await store.upsertSource(source)
            for chunk in stride(from: 0, to: perSource, by: 200) {
                let items = (chunk..<min(perSource, chunk + 200)).map { i -> FeedItem in
                    let id = ContentHasher.stableItemID(sourceID: source.id, externalID: "e\(i)")
                    var attachments: [GwydionCore.Attachment] = []
                    if i % 3 == 0 {
                        attachments.append(GwydionCore.Attachment(
                            id: id + "-img", itemID: id, mediaURL: URL(string: "https://img.example/\(s)/\(i).jpg")!,
                            previewURL: URL(string: "https://img.example/\(s)/\(i)-small.jpg")!, width: 1600, height: 900
                        ))
                    }
                    if i % 20 == 0 {
                        attachments.append(GwydionCore.Attachment(
                            id: id + "-vid", itemID: id, mediaURL: URL(string: "https://media.example/\(s)/\(i).mp4")!,
                            kind: .video, mimeType: "video/mp4", durationSeconds: 42
                        ))
                    }
                    let body = sentence(&rng, 180)
                    let published = now.addingTimeInterval(-Double(s + i * 50) * 37)
                    return FeedItem(
                        id: id, sourceID: source.id, externalID: "e\(i)",
                        canonicalURL: URL(string: "https://feed\(s).example/\(i)"), author: "Author \(i % 97)",
                        publishedAt: published, ingestedAt: published, title: sentence(&rng, 8),
                        summary: String(body.prefix(200)), sanitizedBody: body, contentHash: ContentHasher.sha256Hex(body),
                        hasRemoteMedia: !attachments.isEmpty, attachments: attachments
                    )
                }
                _ = try await store.ingest(items: items, cursor: nil, sourceID: source.id, fetchedAt: now)
            }
        }
    }

    /// Longest time the main actor could not run a job while `body` ran: what a frame would have waited.
    private static func measuringMainActorStall(_ body: () async throws -> Void) async rethrows -> Double {
        let longest = Mutex(0.0)
        let probe = Task.detached {
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let start = clock.now
                await MainActor.run {}
                let elapsed = clock.now - start
                let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
                longest.withLock { $0 = max($0, ms) }
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        try await body()
        probe.cancel()
        _ = await probe.value
        return longest.withLock { $0 }
    }

    private static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    private static func p50(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    private func run(count: Int) async throws -> [String: Double] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-perf-reload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await GwydionStore.open(path: directory.appendingPathComponent("reload.sqlite").path)
        let now = Date()
        try await Self.seed(store, count: count, now: now)
        let model = AppModel(store: store, httpClient: NoNetwork())
        await model.reload()
        await model.startNewEdition()
        let edition = try #require(model.edition)
        // A few saved items, as a real library would have.
        for entry in edition.visibleEntries.prefix(10) {
            if let item = model.itemsByID[entry.itemID] { await model.toggleSaved(item) }
        }
        let clock = ContinuousClock()
        var reloads: [Double] = []
        var stall = 0.0
        for _ in 0..<7 {
            stall = max(stall, try await Self.measuringMainActorStall {
                let start = clock.now
                await model.reload()
                reloads.append(Self.ms(clock.now - start))
            })
        }
        var marks: [Double] = []
        for entry in edition.visibleEntries.dropFirst(10).prefix(15) {
            let start = clock.now
            await model.setState(.read, itemID: entry.itemID)
            marks.append(Self.ms(clock.now - start))
        }
        let start = clock.now
        await model.startNewEdition()
        let startEdition = Self.ms(clock.now - start)
        #expect(model.transientError == nil)
        let k = count / 1000
        return [
            "reload_\(k)k_p50_ms": Self.p50(reloads),
            "reload_\(k)k_main_stall_max_ms": stall,
            "model_mark_read_\(k)k_p50_ms": Self.p50(marks),
            "model_start_edition_\(k)k_ms": startEdition,
        ]
    }

    @Test func reload5kAnd50k() async throws {
        var values = try await run(count: 5_000)
        values.merge(try await run(count: 50_000)) { _, new in new }
        for (key, value) in values.sorted(by: { $0.key < $1.key }) { print("PERF \(key)=\(value)") }
        if let path = ProcessInfo.processInfo.environment["GWYDION_PERF_OUT"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            var merged = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Double] ?? [:]
            merged.merge(values) { _, new in new }
            try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys]).write(to: url)
        }
    }
}

/// The benchmark never refreshes; any request is a test bug.
private struct NoNetwork: HTTPClient {
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw GwydionError.offline
    }
}
