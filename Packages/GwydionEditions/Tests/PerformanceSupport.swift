import Foundation
import GwydionCore

// Shared helpers for the opt-in performance baseline (issues #10 and #51). Synthetic, deterministic
// fixtures only. Nothing here runs unless GWYDION_PERF=1.

let perfEnabled = ProcessInfo.processInfo.environment["GWYDION_PERF"] == "1"

/// SplitMix64: deterministic across runs and machines.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum Corpus {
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

func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    let index = min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))
    return sorted[index]
}

func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

/// Times `body` `count` times and returns every sample in milliseconds.
func sampleMilliseconds(_ count: Int, _ body: () async throws -> Void) async rethrows -> [Double] {
    let clock = ContinuousClock()
    var samples: [Double] = []
    for _ in 0..<count {
        let start = clock.now
        try await body()
        samples.append(milliseconds(clock.now - start))
    }
    return samples
}

/// Merges `values` into the JSON file named by GWYDION_PERF_OUT (each `swift test` run of
/// `scripts/perf_baseline.sh` adds its own keys).
func recordPerfResults(_ values: [String: Double]) throws {
    for (key, value) in values.sorted(by: { $0.key < $1.key }) { print("PERF \(key)=\(value)") }
    guard let path = ProcessInfo.processInfo.environment["GWYDION_PERF_OUT"], !path.isEmpty else { return }
    let url = URL(fileURLWithPath: path)
    var merged = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Double] ?? [:]
    merged.merge(values) { _, new in new }
    let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

enum PerfFixture {
    /// One synthetic item. Every third item has a lead image (with a preview and declared size) and
    /// every twentieth a video, so attachment hydration is part of every measurement.
    static func item(sourceID: String, index i: Int, published: Date, rng: inout SeededRNG) -> FeedItem {
        let title = Corpus.sentence(&rng, words: 8)
        let body = Corpus.sentence(&rng, words: 180)
        let id = ContentHasher.stableItemID(sourceID: sourceID, externalID: "e\(i)")
        var attachments: [Attachment] = []
        if i % 3 == 0 {
            attachments.append(Attachment(
                id: id + "-img", itemID: id,
                mediaURL: URL(string: "https://img.\(sourceID).example/\(i).jpg")!, kind: .image,
                altText: "Alt \(i)", previewURL: URL(string: "https://img.\(sourceID).example/\(i)-small.jpg")!,
                width: 1600, height: 900
            ))
        }
        if i % 20 == 0 {
            attachments.append(Attachment(
                id: id + "-vid", itemID: id,
                mediaURL: URL(string: "https://media.\(sourceID).example/\(i).mp4")!, kind: .video,
                mimeType: "video/mp4", durationSeconds: 42
            ))
        }
        return FeedItem(
            id: id, sourceID: sourceID, externalID: "e\(i)",
            canonicalURL: URL(string: "https://\(sourceID).example/story/\(i)"),
            author: "Author \(i % 97)",
            publishedAt: published, ingestedAt: published, title: title,
            summary: String(body.prefix(200)), sanitizedBody: body,
            contentHash: ContentHasher.sha256Hex(body),
            hasRemoteMedia: !attachments.isEmpty,
            attachments: attachments
        )
    }
}
