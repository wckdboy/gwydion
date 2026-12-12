import Foundation
import Testing
import GwydionCore
@testable import GwydionStorage

// Issue #16: image attachment metadata (migration v4) and media URLs for cache purging.

@Suite("Image attachment storage")
struct ImageAttachmentStorageTests {
    @Test("Upgrading a v3 database keeps attachments, adds NULL metadata and keeps their order")
    func upgradeFromV3() async throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try await GwydionMigrations.apply(to: db, migrations: GwydionMigrations.all.filter { $0.version <= 3 })
        #expect(try await GwydionMigrations.currentVersion(of: db) == 3)

        try await db.execute(
            "INSERT INTO sources (id, feed_url, title, provider) VALUES ('s', 'https://s.example.com/feed', 'S', 'rss');"
        )
        try await db.execute("""
            INSERT INTO items (id, source_id, external_id, published_at, ingested_at, title, summary, sanitized_body, content_hash)
            VALUES ('i', 's', 'e', 1800000000, 1800000000, 'T', '', '', 'h');
            """)
        for (id, url) in [("a2", "https://img.example.com/second.jpg"), ("a1", "https://img.example.com/first.jpg")] {
            try await db.execute(
                "INSERT INTO attachments (id, item_id, media_url, kind, alt_text) VALUES (?, 'i', ?, 'image', 'alt');",
                bindings: [.text(id), .text(url)]
            )
        }

        try await GwydionMigrations.apply(to: db)
        #expect(try await GwydionMigrations.currentVersion(of: db) == GwydionMigrations.all.map(\.version).max())

        let item = try #require(try await GwydionStore(database: db).item(id: "i"))
        #expect(item.attachments.map(\.id) == ["a2", "a1"], "pre-v4 rows keep insertion order")
        #expect(item.attachments.allSatisfy { $0.previewURL == nil && $0.width == nil && $0.height == nil && $0.altText == "alt" })
    }

    @Test("Preview URL, dimensions and source order round-trip")
    func roundTrip() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let itemID = ContentHasher.stableItemID(sourceID: "s", externalID: "e")
        let attachments = [
            Attachment(id: "z", itemID: itemID, mediaURL: URL(string: "https://img.example.com/lead.jpg")!, kind: .image,
                       altText: "Lead", previewURL: URL(string: "https://img.example.com/lead-small.jpg"), width: 1600, height: 900),
            Attachment(id: "a", itemID: itemID, mediaURL: URL(string: "https://img.example.com/second.jpg")!, kind: .image),
            Attachment(id: "m", itemID: itemID, mediaURL: URL(string: "https://cdn.example.com/ep.mp3")!, kind: .audio),
        ]
        let item = FeedItem(
            id: itemID, sourceID: "s", externalID: "e", publishedAt: t0, ingestedAt: t0,
            title: "T", summary: "", sanitizedBody: "", contentHash: "h", attachments: attachments
        )
        _ = try await store.ingest(items: [item], cursor: nil, sourceID: "s", fetchedAt: t0)
        let loaded = try #require(try await store.item(id: itemID))
        #expect(loaded.attachments == attachments, "IDs sort differently from source order; order must follow position")
        #expect(loaded.primaryImage?.id == "z")
    }

    @Test("Media URLs for purging cover a source's media and previews, minus URLs other sources still use")
    func purgeURLs() async throws {
        var social = makeSource("acct-src")
        social.accountID = "acct"
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b"), social])
        let shared = URL(string: "https://img.example.com/shared.jpg")!
        func item(_ source: String, _ external: String, _ urls: [(URL, URL?)]) -> FeedItem {
            let id = ContentHasher.stableItemID(sourceID: source, externalID: external)
            return FeedItem(
                id: id, sourceID: source, externalID: external, publishedAt: t0, ingestedAt: t0,
                title: external, summary: "", sanitizedBody: "", contentHash: external,
                attachments: urls.enumerated().map { index, pair in
                    Attachment(id: "\(id)-\(index)", itemID: id, mediaURL: pair.0, kind: .image, previewURL: pair.1)
                }
            )
        }
        _ = try await store.ingest(items: [
            item("a", "1", [(URL(string: "https://img.example.com/a1.jpg")!, URL(string: "https://img.example.com/a1-small.jpg")), (shared, nil)]),
        ], cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [item("b", "1", [(shared, nil)])], cursor: nil, sourceID: "b", fetchedAt: t0)
        _ = try await store.ingest(items: [item("acct-src", "1", [(URL(string: "https://img.example.com/social.jpg")!, nil)])], cursor: nil, sourceID: "acct-src", fetchedAt: t0)

        #expect(try await store.cachedMediaURLs(forSourceID: "a").map(\.absoluteString) == [
            "https://img.example.com/a1-small.jpg",
            "https://img.example.com/a1.jpg",
        ])
        #expect(try await store.cachedMediaURLs(forAccountID: "acct").map(\.absoluteString) == ["https://img.example.com/social.jpg"])
        #expect(try await store.cachedMediaURLs(forSourceID: "missing").isEmpty)

        try await store.removeSource(id: "b")
        #expect(try await store.cachedMediaURLs(forSourceID: "a").contains(shared), "no longer shared once b is gone")
    }

    @Test("Images a refresh replaced are still purged with their source, except URLs another source uses (issue #27)")
    func displacedImagesArePurged() async throws {
        var social = makeSource("acct-src")
        social.accountID = "acct"
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b"), social])
        func item(_ source: String, _ hash: String, _ urls: [(String, String?)]) -> FeedItem {
            let id = ContentHasher.stableItemID(sourceID: source, externalID: "1")
            return FeedItem(
                id: id, sourceID: source, externalID: "1", publishedAt: t0, ingestedAt: t0,
                title: "T", summary: "", sanitizedBody: "", contentHash: hash,
                attachments: urls.enumerated().map { index, pair in
                    Attachment(id: "\(id)-\(index)", itemID: id, mediaURL: URL(string: pair.0)!, kind: .image,
                               previewURL: pair.1.flatMap(URL.init(string:)))
                }
            )
        }
        let base = "https://img.example.com/"
        _ = try await store.ingest(items: [item("a", "v1", [(base + "a.jpg", base + "a-small.jpg"), (base + "shared.jpg", nil)])],
                                   cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [item("b", "v1", [(base + "shared.jpg", nil)])], cursor: nil, sourceID: "b", fetchedAt: t0)
        // The feed swaps its image (A → B) and drops the shared one.
        _ = try await store.ingest(items: [item("a", "v2", [(base + "b.jpg", nil)])], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.cachedMediaURLs(forSourceID: "a").map(\.absoluteString) == [
            base + "a-small.jpg", base + "a.jpg", base + "b.jpg",
        ], "the replaced image and preview are purged too; shared.jpg is still used by b")

        _ = try await store.ingest(items: [item("acct-src", "v1", [(base + "old.jpg", nil)])], cursor: nil, sourceID: "acct-src", fetchedAt: t0)
        _ = try await store.ingest(items: [item("acct-src", "v2", [])], cursor: nil, sourceID: "acct-src", fetchedAt: t0)
        #expect(try await store.cachedMediaURLs(forAccountID: "acct").map(\.absoluteString) == [base + "old.jpg"])

        try await store.removeSource(id: "a")
        let leftovers = try await store.database.query("SELECT COUNT(*) AS n FROM displaced_media WHERE source_id = 'a';")
        #expect(leftovers.first?.int("n") == 0, "displaced rows cascade with their source")
    }

    @Test("Displaced image URLs are capped per source, keeping the newest")
    func displacedMediaIsBounded() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let id = ContentHasher.stableItemID(sourceID: "a", externalID: "1")
        func item(_ round: Int) -> FeedItem {
            FeedItem(
                id: id, sourceID: "a", externalID: "1", publishedAt: t0, ingestedAt: t0,
                title: "T", summary: "", sanitizedBody: "", contentHash: "v\(round)",
                attachments: (0..<24).map { index in
                    Attachment(id: "\(id)-\(index)", itemID: id, mediaURL: URL(string: "https://img.example.com/\(round)/\(index).jpg")!,
                               kind: .image, previewURL: URL(string: "https://img.example.com/\(round)/\(index)-small.jpg"))
                }
            )
        }
        // 45 rewrites displace 44 × 48 = 2,112 URLs.
        for round in 0..<45 {
            _ = try await store.ingest(items: [item(round)], cursor: nil, sourceID: "a", fetchedAt: t0)
        }
        let rows = try await store.database.query("SELECT COUNT(*) AS n FROM displaced_media WHERE source_id = 'a';")
        #expect(rows.first?.int("n") == GwydionStore.displacedMediaLimit)
        let urls = try await store.cachedMediaURLs(forSourceID: "a").map(\.absoluteString)
        #expect(urls.contains("https://img.example.com/43/0.jpg"), "the newest displaced URLs are kept")
        #expect(!urls.contains("https://img.example.com/0/0.jpg"), "the oldest are dropped")
    }

    @Test("A refetch that only changes Unicode normalisation still rewrites the stored text (review of PR #58)")
    func normalisationChangeIsNotSkipped() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let id = ContentHasher.stableItemID(sourceID: "s", externalID: "1")
        func item(author: String) -> FeedItem {
            FeedItem(id: id, sourceID: "s", externalID: "1", author: author, publishedAt: t0, ingestedAt: t0,
                     title: "T", summary: "", sanitizedBody: "", contentHash: "h")
        }
        _ = try await store.ingest(items: [item(author: "Rene\u{301}")], cursor: nil, sourceID: "s", fetchedAt: t0)
        _ = try await store.ingest(items: [item(author: "Ren\u{E9}")], cursor: nil, sourceID: "s", fetchedAt: t0)
        let rows = try await store.database.query("SELECT hex(author) AS h FROM items WHERE id = ?;", bindings: [.text(id)])
        #expect(rows.first?.string("h") == "52656EC3A9", "the composed form must be stored")
    }
}
