import Foundation
import Testing
import GwydionCore
@testable import GwydionStorage

// Issue #44: video and audio metadata on attachments (migrations v7 and v8).

@Suite("Media attachment storage")
struct MediaAttachmentStorageTests {
    @Test("Upgrading a v6 database keeps video attachments and adds NULL MIME type and duration")
    func upgradeFromV6() async throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try await GwydionMigrations.apply(to: db, migrations: GwydionMigrations.all.filter { $0.version <= 6 })
        #expect(try await GwydionMigrations.currentVersion(of: db) == 6)

        try await db.execute(
            "INSERT INTO sources (id, feed_url, title, provider) VALUES ('s', 'https://s.example.com/feed', 'S', 'rss');"
        )
        try await db.execute("""
            INSERT INTO items (id, source_id, external_id, published_at, ingested_at, title, summary, sanitized_body, content_hash)
            VALUES ('i', 's', 'e', 1800000000, 1800000000, 'T', '', '', 'h');
            """)
        try await db.execute("""
            INSERT INTO attachments (id, item_id, media_url, kind, alt_text, preview_url, width, height, position)
            VALUES ('v', 'i', 'https://media.example.com/clip.mp4', 'video', 'A clip', 'https://media.example.com/poster.jpg', 1280, 720, 0);
            """)

        try await GwydionMigrations.apply(to: db)
        #expect(try await GwydionMigrations.currentVersion(of: db) == GwydionMigrations.all.map(\.version).max())
        let columns = try await db.query("PRAGMA table_info(attachments);").compactMap { $0.string("name") }
        #expect(columns.contains("mime_type") && columns.contains("duration_seconds") && columns.contains("loops"))

        let item = try #require(try await GwydionStore(database: db).item(id: "i"))
        let video = try #require(item.attachments.first)
        #expect(video.kind == .video)
        #expect(video.previewURL?.absoluteString == "https://media.example.com/poster.jpg")
        #expect(video.mimeType == nil && video.durationSeconds == nil)
        #expect(!video.loops)
        #expect(item.leadVisual?.id == "v")
    }

    @Test("A looping GIF-style clip round-trips its loops flag")
    func loopsRoundTrip() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let itemID = ContentHasher.stableItemID(sourceID: "s", externalID: "e")
        let item = FeedItem(
            id: itemID, sourceID: "s", externalID: "e", publishedAt: t0, ingestedAt: t0,
            title: "T", summary: "", sanitizedBody: "", contentHash: "h",
            attachments: [
                Attachment(id: "g", itemID: itemID, mediaURL: URL(string: "https://media.example.com/g.mp4")!, kind: .video, loops: true),
                Attachment(id: "v", itemID: itemID, mediaURL: URL(string: "https://media.example.com/v.mp4")!, kind: .video),
            ]
        )
        _ = try await store.ingest(items: [item], cursor: nil, sourceID: "s", fetchedAt: t0)
        let loaded = try #require(try await store.item(id: itemID))
        #expect(loaded.attachments.map(\.loops) == [true, false])
    }

    @Test("Video MIME type, duration, poster and dimensions round-trip; a refresh updates them")
    func roundTripAndRefresh() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let itemID = ContentHasher.stableItemID(sourceID: "s", externalID: "e")
        func item(duration: Double?, hash: String) -> FeedItem {
            FeedItem(
                id: itemID, sourceID: "s", externalID: "e", publishedAt: t0, ingestedAt: t0,
                title: "T", summary: "", sanitizedBody: "", contentHash: hash,
                attachments: [
                    Attachment(id: "v", itemID: itemID, mediaURL: URL(string: "https://media.example.com/clip.mp4")!, kind: .video,
                               altText: "Clip", previewURL: URL(string: "https://media.example.com/poster.jpg"),
                               width: 1920, height: 1080, mimeType: "video/mp4", durationSeconds: duration),
                    Attachment(id: "a", itemID: itemID, mediaURL: URL(string: "https://media.example.com/ep.mp3")!, kind: .audio,
                               mimeType: "audio/mpeg", durationSeconds: 3_605),
                ]
            )
        }
        _ = try await store.ingest(items: [item(duration: 88.65, hash: "v1")], cursor: nil, sourceID: "s", fetchedAt: t0)
        var loaded = try #require(try await store.item(id: itemID))
        #expect(loaded.attachments == item(duration: 88.65, hash: "v1").attachments)
        #expect(loaded.videoAttachments.first?.posterImage?.mediaURL.absoluteString == "https://media.example.com/poster.jpg")
        #expect(loaded.audioAttachments.first?.durationSeconds == 3_605)

        _ = try await store.ingest(items: [item(duration: 90, hash: "v2")], cursor: nil, sourceID: "s", fetchedAt: t0)
        loaded = try #require(try await store.item(id: itemID))
        #expect(loaded.videoAttachments.first?.durationSeconds == 90)
    }

    @Test("Video posters are purged with their source (they are cached by the image pipeline)")
    func posterIsPurged() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let itemID = ContentHasher.stableItemID(sourceID: "s", externalID: "e")
        let item = FeedItem(
            id: itemID, sourceID: "s", externalID: "e", publishedAt: t0, ingestedAt: t0,
            title: "T", summary: "", sanitizedBody: "", contentHash: "h",
            attachments: [
                Attachment(id: "v", itemID: itemID, mediaURL: URL(string: "https://media.example.com/clip.m3u8")!, kind: .video,
                           previewURL: URL(string: "https://media.example.com/poster.jpg")),
            ]
        )
        _ = try await store.ingest(items: [item], cursor: nil, sourceID: "s", fetchedAt: t0)
        #expect(try await store.cachedMediaURLs(forSourceID: "s").map(\.absoluteString).contains("https://media.example.com/poster.jpg"))
    }
}
