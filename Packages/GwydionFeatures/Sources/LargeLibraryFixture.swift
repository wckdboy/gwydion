import Foundation
import GwydionConnectors
import GwydionCore
import GwydionStorage

/// A synthetic large library for profiling (issue #51), used only with `--uitesting` (in-memory store) and
/// `--uitesting-large-library`. Demo sources (never fetched from the network) with generated text; every other
/// item has a lead image on the reserved demo media host, drawn on the device (`DemoMediaHTTPClient`).
enum LargeLibraryFixture {
    static let argument = "--uitesting-large-library"

    static func seed(_ store: GwydionStore, itemCount: Int = 2_000, sourceCount: Int = 40, now: Date = Date()) async throws {
        let words = ["signal", "harbor", "lattice", "meridian", "quartz", "ember", "fjord", "cipher", "orbit", "tundra",
                     "archive", "beacon", "canopy", "delta", "estuary", "filament", "glacier", "horizon", "isotope", "juniper",
                     "kelp", "lumen", "mosaic", "nebula", "obsidian", "prism", "quarry", "relay", "sextant", "tributary"]
        var state: UInt64 = 51
        func next() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(truncatingIfNeeded: state >> 33)
        }
        func sentence(_ count: Int) -> String {
            (0..<count).map { _ in words[next() % words.count] }.joined(separator: " ")
        }
        let sizes = [(1600, 900), (1200, 1200), (900, 1400), (2000, 800)]
        let perSource = max(1, itemCount / sourceCount)
        for s in 0..<sourceCount {
            let source = Source(
                id: "perf-src-\(s)",
                feedURL: URL(string: "https://\(DemoMediaHTTPClient.host)/perf/\(s).xml")!,
                title: "Synthetic source \(s)",
                provider: .demo
            )
            try await store.upsertSource(source)
            let items = (0..<perSource).map { i -> FeedItem in
                let id = ContentHasher.stableItemID(sourceID: source.id, externalID: "\(i)")
                let body = (0..<5).map { _ in sentence(40) }.joined(separator: "\n\n")
                var attachments: [Attachment] = []
                if i % 2 == 0 {
                    let (w, h) = sizes[(s + i) % sizes.count]
                    attachments.append(Attachment(
                        id: id + "-img", itemID: id,
                        mediaURL: URL(string: "https://\(DemoMediaHTTPClient.host)/media/perf\(s)x\(i)-\(w)x\(h).png")!,
                        altText: "Synthetic image", width: w, height: h
                    ))
                }
                let published = now.addingTimeInterval(-Double(i * sourceCount + s) * 300)
                return FeedItem(
                    id: id, sourceID: source.id, externalID: "\(i)",
                    canonicalURL: URL(string: "https://\(DemoMediaHTTPClient.host)/perf/\(s)/\(i)"),
                    author: "Author \(i % 23)",
                    publishedAt: published, ingestedAt: published,
                    title: sentence(7).capitalized, summary: String(body.prefix(220)), sanitizedBody: body,
                    contentHash: ContentHasher.sha256Hex(body), hasRemoteMedia: !attachments.isEmpty,
                    attachments: attachments
                )
            }
            _ = try await store.ingest(items: items, cursor: nil, sourceID: source.id, fetchedAt: now)
        }
    }
}
