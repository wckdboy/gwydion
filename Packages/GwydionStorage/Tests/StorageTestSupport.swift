import Foundation
import GwydionCore
@testable import GwydionStorage

let t0 = Date(timeIntervalSince1970: 1_800_000_000)

func hours(_ h: Double) -> TimeInterval { h * 3600 }

func makeSource(
    _ id: String,
    title: String? = nil,
    isPaused: Bool = false
) -> Source {
    Source(
        id: id,
        feedURL: URL(string: "https://\(id).example.com/feed.xml")!,
        siteURL: URL(string: "https://\(id).example.com/"),
        title: title ?? "Source \(id)",
        isPaused: isPaused
    )
}

func makeItem(
    sourceID: String,
    externalID: String,
    id: String? = nil,
    title: String? = nil,
    author: String? = nil,
    body: String? = nil,
    publishedAt: Date = t0,
    ingestedAt: Date = t0,
    attachments: [URL] = []
) -> FeedItem {
    let itemID = id ?? ContentHasher.stableItemID(sourceID: sourceID, externalID: externalID)
    let title = title ?? "Item \(externalID)"
    return FeedItem(
        id: itemID,
        sourceID: sourceID,
        externalID: externalID,
        canonicalURL: URL(string: "https://\(sourceID).example.com/\(externalID)"),
        author: author,
        publishedAt: publishedAt,
        ingestedAt: ingestedAt,
        title: title,
        summary: "Summary of \(title)",
        sanitizedBody: body ?? "Body of \(title)",
        contentHash: ContentHasher.sha256Hex(title + (body ?? "")),
        attachments: attachments.enumerated().map { index, url in
            Attachment(id: "\(itemID)-att\(index)", itemID: itemID, mediaURL: url, kind: .image, altText: "alt \(index)")
        }
    )
}

func makeStore(sources: [Source] = []) async throws -> GwydionStore {
    let store = try await GwydionStore.openInMemory()
    for source in sources {
        try await store.upsertSource(source)
    }
    return store
}

extension GwydionStore {
    /// Raw row count helper for asserting cascades.
    func count(_ table: String, where clause: String = "1 = 1", _ bindings: [SQLiteValue] = []) async throws -> Int {
        let rows = try await database.query("SELECT COUNT(*) AS c FROM \(table) WHERE \(clause);", bindings: bindings)
        return rows.first?.int("c") ?? -1
    }
}
