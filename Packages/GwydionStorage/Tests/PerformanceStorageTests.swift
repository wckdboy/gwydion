import Foundation
import Testing
import GwydionCore
@testable import GwydionStorage

/// Storage changes from the measured performance pass (issue #51): migration v9's indexes, the two-step search,
/// skipping unchanged items on re-ingest, and the existence-only lookup editions use.
@Suite("Performance pass (issue #51)")
struct PerformanceStorageTests {
    private static let words = ["signal", "harbor", "lattice", "meridian", "quartz", "ember", "fjord", "cipher", "orbit",
                                "tundra", "archive", "beacon", "canopy", "delta", "estuary", "glacier", "horizon", "prism"]

    /// `count` items over three sources with distinct publication times, deterministic text.
    private static func corpus(count: Int, sourceIDs: [String] = ["a", "b", "c"]) -> [String: [FeedItem]] {
        var state: UInt64 = 7
        func word() -> String {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return words[Int(state >> 33) % words.count]
        }
        var result: [String: [FeedItem]] = [:]
        for i in 0..<count {
            let source = sourceIDs[i % sourceIDs.count]
            let title = (0..<5).map { _ in word() }.joined(separator: " ")
            let body = (0..<30).map { _ in word() }.joined(separator: " ")
            result[source, default: []].append(makeItem(
                sourceID: source, externalID: "e\(i)", title: title, author: "Author \(i % 7)", body: body,
                publishedAt: t0.addingTimeInterval(-Double(i) * 61), ingestedAt: t0.addingTimeInterval(-Double(i) * 61)
            ))
        }
        return result
    }

    private static func seed(_ store: GwydionStore, _ corpus: [String: [FeedItem]]) async throws {
        for (source, items) in corpus.sorted(by: { $0.key < $1.key }) {
            try await store.upsertSource(makeSource(source))
            _ = try await store.ingest(items: items, cursor: nil, sourceID: source, fetchedAt: t0)
        }
    }

    /// The search query before issue #51, kept as the ordering reference.
    private static func referenceSearch(_ store: GwydionStore, _ text: String, limit: Int, offset: Int) async throws -> [String] {
        let fts = text.split(whereSeparator: \.isWhitespace)
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
            .joined(separator: " AND ")
        let rows = try await store.database.query(
            """
            SELECT i.id FROM items_fts
            JOIN items i ON i.id = items_fts.item_id
            JOIN sources s ON s.id = i.source_id
            WHERE items_fts MATCH ?
            ORDER BY bm25(items_fts), i.published_at DESC LIMIT ? OFFSET ?;
            """,
            bindings: [.text(fts), .integer(Int64(limit)), .integer(Int64(offset))]
        )
        return rows.compactMap { $0.string("id") }
    }

    private static func plan(_ store: GwydionStore, _ sql: String, _ bindings: [SQLiteValue]) async throws -> String {
        try await store.database.query("EXPLAIN QUERY PLAN " + sql, bindings: bindings)
            .compactMap { $0.string("detail") }.joined(separator: "\n")
    }

    @Test("Upgrading a v8 library to v9 adds the indexes and keeps search, counts and editions working")
    func upgradeFromV8() async throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try await GwydionMigrations.apply(to: db, migrations: GwydionMigrations.all.filter { $0.version <= 8 })
        #expect(try await GwydionMigrations.currentVersion(of: db) == 8)
        let store = GwydionStore(database: db)
        try await Self.seed(store, Self.corpus(count: 300))
        let before = try await store.search(SearchQuery(text: "harbor", limit: 40)).map(\.id)
        let unreadBefore = try await store.countUnreadItems(ingestedAfter: t0.addingTimeInterval(-3_000))

        try await GwydionMigrations.apply(to: db)
        #expect(try await GwydionMigrations.currentVersion(of: db) == 9)
        let indexes = Set(try await db.query("SELECT name FROM sqlite_master WHERE type = 'index';").compactMap { $0.string("name") })
        #expect(indexes.isSuperset(of: ["idx_items_ingested", "idx_items_fts_rowid"]))

        #expect(try await store.search(SearchQuery(text: "harbor", limit: 40)).map(\.id) == before)
        #expect(try await store.countUnreadItems(ingestedAfter: t0.addingTimeInterval(-3_000)) == unreadBefore)
        #expect(unreadBefore == 50, "items ingested less than 3,000 s before t0, one every 61 s")

        let countPlan = try await Self.plan(
            store,
            "SELECT COUNT(*) FROM items i JOIN sources s ON s.id = i.source_id LEFT JOIN item_states st ON st.item_id = i.id WHERE s.is_paused = 0 AND i.ingested_at > ? AND st.read_at IS NULL AND st.skipped_at IS NULL;",
            [.double(t0.timeIntervalSince1970)]
        )
        #expect(countPlan.contains("idx_items_ingested"), "new-arrivals count must not scan every item: \(countPlan)")
        let rankPlan = try await Self.plan(
            store,
            "SELECT items_fts.rowid FROM items_fts JOIN items i ON i.fts_rowid = items_fts.rowid WHERE items_fts MATCH ? ORDER BY bm25(items_fts), i.published_at DESC, items_fts.rowid LIMIT 50;",
            [.text("\"harbor\"*")]
        )
        #expect(rankPlan.contains("COVERING INDEX idx_items_fts_rowid"), "ranking must not read item rows: \(rankPlan)")

        // Ingest, re-ingest and delete still keep the index and items in step after the upgrade.
        let extra = makeItem(sourceID: "a", externalID: "after-upgrade", title: "zeppelin arrives", publishedAt: t0)
        _ = try await store.ingest(items: [extra], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.search(SearchQuery(text: "zeppelin")).map(\.id) == [extra.id])
        try await store.deleteItem(id: extra.id)
        #expect(try await store.search(SearchQuery(text: "zeppelin")).isEmpty)
    }

    @Test("Search returns the same order and pages as the query it replaced")
    func searchMatchesReference() async throws {
        let store = try await makeStore()
        try await Self.seed(store, Self.corpus(count: 600))
        for text in ["harbor", "sig", "quartz ember", "prism delta horizon", "glacier", "Author", "nothingmatches"] {
            for (limit, offset) in [(50, 0), (50, 50), (7, 3), (100, 0)] {
                let found = try await store.search(SearchQuery(text: text, limit: limit, offset: offset))
                #expect(found.map(\.id) == (try await Self.referenceSearch(store, text, limit: limit, offset: offset)), "\(text) \(limit)/\(offset)")
                #expect(found.allSatisfy { $0.sourceTitle.hasPrefix("Source ") && !$0.snippet.isEmpty })
            }
        }
    }

    @Test("Re-ingesting an unchanged item rewrites nothing; any change to it, its media or its source title does")
    func unchangedItemsAreSkipped() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let image = URL(string: "https://a.example.com/1.png")!
        let original = makeItem(sourceID: "a", externalID: "x", title: "Original title", attachments: [image])
        _ = try await store.ingest(items: [original], cursor: nil, sourceID: "a", fetchedAt: t0)
        // Log every write to the item's rows (temporary triggers live only on this connection).
        try await store.database.executeScript("""
            CREATE TEMP TABLE writes (what TEXT NOT NULL);
            CREATE TEMP TRIGGER log_item_update AFTER UPDATE ON items BEGIN INSERT INTO writes VALUES ('item'); END;
            CREATE TEMP TRIGGER log_attachment_delete AFTER DELETE ON attachments BEGIN INSERT INTO writes VALUES ('attachment'); END;
            """)
        func writes() async throws -> [String] {
            let rows = try await store.database.query("SELECT what FROM writes ORDER BY rowid;")
            try await store.database.execute("DELETE FROM writes;")
            return rows.compactMap { $0.string("what") }
        }
        let ftsRows = try await store.ftsRowCount()

        let summary = try await store.ingest(items: [original], cursor: nil, sourceID: "a", fetchedAt: t0.addingTimeInterval(60))
        #expect(summary == IngestSummary(sourceID: "a", insertedCount: 0, updatedCount: 1, totalProcessed: 1))
        #expect(try await writes().isEmpty, "an unchanged item is not rewritten")
        #expect(try await store.ftsRowCount() == ftsRows)
        #expect(try await store.item(id: original.id) == original)
        #expect(try await store.source(id: "a")?.lastFetchedAt == t0.addingTimeInterval(60), "the source still records the fetch")

        // A changed attachment (alt text only) rewrites the item.
        let newAlt = FeedItem(
            id: original.id, sourceID: "a", externalID: "x", canonicalURL: original.canonicalURL, publishedAt: original.publishedAt,
            ingestedAt: original.ingestedAt, title: original.title, summary: original.summary, sanitizedBody: original.sanitizedBody,
            contentHash: original.contentHash,
            attachments: [Attachment(id: original.attachments[0].id, itemID: original.id, mediaURL: image, kind: .image, altText: "changed")]
        )
        _ = try await store.ingest(items: [newAlt], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.item(id: original.id)?.attachments.first?.altText == "changed")
        #expect(try await writes().sorted() == ["attachment", "item", "item"], "item and fts_rowid updated, attachments replaced")

        // A changed title is re-indexed.
        let retitled = makeItem(sourceID: "a", externalID: "x", title: "Renamed story", attachments: [image])
        _ = try await store.ingest(items: [retitled], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.search(SearchQuery(text: "Renamed")).map(\.id) == [original.id])
        #expect(try await store.search(SearchQuery(text: "Original")).isEmpty)

        // A renamed source is re-indexed on the next ingest even though the item itself is unchanged.
        var renamed = makeSource("a")
        renamed.title = "Zebra Gazette"
        try await store.upsertSource(renamed)
        _ = try await writes()
        _ = try await store.ingest(items: [retitled], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await writes().isEmpty == false, "a renamed source re-indexes the item")
        #expect(try await store.search(SearchQuery(text: "Zebra")).map(\.id) == [original.id])
        #expect(try await store.ftsRowCount() == 1)
        #expect(try await store.count("attachments") == 1)
    }

    @Test("Accessible item IDs report exactly the items that still exist")
    func accessibleIDs() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let items = (0..<3).map { makeItem(sourceID: "a", externalID: "\($0)") }
        _ = try await store.ingest(items: items, cursor: nil, sourceID: "a", fetchedAt: t0)
        try await store.deleteItem(id: items[1].id)
        #expect(try await store.accessibleItemIDs(items.map(\.id) + ["missing"]) == [items[0].id, items[2].id])
        #expect(try await store.accessibleItemIDs([]).isEmpty)
    }
}
