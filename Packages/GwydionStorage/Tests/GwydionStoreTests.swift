import Foundation
import Testing

private let latestVersion = GwydionMigrations.all.map(\.version).max() ?? 0
import GwydionCore
@testable import GwydionStorage

@Suite("Migrations")
struct MigrationTests {
    @Test("Opening a store applies every migration and records the schema version")
    func recordsVersion() async throws {
        let store = try await makeStore()
        let expected = try #require(GwydionMigrations.all.map(\.version).max())
        #expect(try await GwydionMigrations.currentVersion(of: store.database) == expected)
        #expect(try await store.count("schema_migrations") == GwydionMigrations.all.count)
        for table in ["sources", "items", "attachments", "fetch_cursors", "item_states", "editions", "edition_entries", "bookmarks", "items_fts"] {
            #expect(try await store.count("sqlite_master", where: "name = ?", [.text(table)]) == 1, "missing \(table)")
        }
    }

    @Test("Re-applying migrations is a no-op")
    func idempotent() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        try await GwydionMigrations.apply(to: store.database)
        try await GwydionMigrations.apply(to: store.database)
        #expect(try await store.count("schema_migrations") == GwydionMigrations.all.count)
        #expect(try await store.listSources().count == 1, "re-applying must not wipe data")
    }

    @Test("New migrations apply forward exactly once")
    func forwardMigration() async throws {
        let store = try await makeStore()
        let next = latestVersion + 1
        let extra = SchemaMigration(version: next, name: "add_test_table", sql: "CREATE TABLE test_next (id INTEGER PRIMARY KEY);")
        try await GwydionMigrations.apply(to: store.database, migrations: GwydionMigrations.all + [extra])
        try await GwydionMigrations.apply(to: store.database, migrations: GwydionMigrations.all + [extra])
        #expect(try await GwydionMigrations.currentVersion(of: store.database) == next)
        #expect(try await store.count("schema_migrations", where: "version = \(next)") == 1)
    }

    @Test("A failing migration rolls back completely and leaves the version unchanged")
    func failingMigrationRollsBack() async throws {
        let store = try await makeStore()
        let broken = SchemaMigration(
            version: latestVersion + 1,
            name: "broken",
            sql: "CREATE TABLE half_done (id INTEGER); INSERT INTO table_that_does_not_exist VALUES (1);"
        )
        await #expect(throws: GwydionError.self) {
            try await GwydionMigrations.apply(to: store.database, migrations: GwydionMigrations.all + [broken])
        }
        #expect(try await GwydionMigrations.currentVersion(of: store.database) == latestVersion)
        #expect(try await store.count("sqlite_master", where: "name = 'half_done'") == 0)
    }

    @Test("Reopening an on-disk store keeps data and does not re-run migrations")
    func reopenOnDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("store.sqlite").path
        do {
            let store = try await GwydionStore.open(path: path)
            try await store.upsertSource(makeSource("disk"))
        }
        let reopened = try await GwydionStore.open(path: path)
        #expect(try await reopened.listSources().map(\.id) == ["disk"])
        #expect(try await reopened.count("schema_migrations") == GwydionMigrations.all.count)
    }
}

@Suite("Sources and cursors")
struct SourceRepositoryTests {
    @Test("Sources round-trip and list ordered by group then title")
    func roundTrip() async throws {
        var b = makeSource("b", title: "Beta")
        b.groupName = "A-Group"
        b.capabilities = [.readTimeline, .search]
        b.accountID = "acct"
        let a = makeSource("a", title: "Alpha")
        let store = try await makeStore(sources: [a, b])
        let listed = try await store.listSources()
        #expect(listed.map(\.id) == ["b", "a"])
        #expect(listed.first == b)
        #expect(try await store.source(id: "a") == a)
        #expect(try await store.source(id: "missing") == nil)
    }

    @Test("Health, pause and upsert updates persist")
    func updates() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        try await store.updateSourceHealth(id: "a", health: .failed, lastFetchedAt: t0, errorMessage: "boom")
        try await store.setSourcePaused(id: "a", isPaused: true)
        var source = try #require(try await store.source(id: "a"))
        #expect(source.health == .failed)
        #expect(source.lastErrorMessage == "boom")
        #expect(source.lastFetchedAt == t0)
        #expect(source.isPaused)

        // nil lastFetchedAt keeps the previous successful fetch time.
        try await store.updateSourceHealth(id: "a", health: .rateLimited, lastFetchedAt: nil, errorMessage: nil)
        source = try #require(try await store.source(id: "a"))
        #expect(source.lastFetchedAt == t0)
        #expect(source.health == .rateLimited)
        #expect(source.lastErrorMessage == nil)

        source.title = "Renamed"
        try await store.upsertSource(source)
        #expect(try await store.listSources().map(\.title) == ["Renamed"])
    }

    @Test("The sources.capabilities column default matches ConnectorCapabilities.openFeedDefault")
    func capabilitiesColumnDefault() async throws {
        let store = try await makeStore()
        try await store.database.execute(
            "INSERT INTO sources (id, feed_url, title, provider) VALUES ('raw', 'https://raw.example.com/feed', 'Raw', 'rss');"
        )
        let source = try #require(try await store.source(id: "raw"))
        #expect(source.capabilities == .openFeedDefault)
    }

    @Test("deferFetch sets retryAfter but keeps ETag, Last-Modified and opaque cursor")
    func deferKeepsValidators() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let cursor = FetchCursor(sourceID: "a", opaqueCursor: "page-2", etag: "\"e1\"", lastModified: "lm-1")
        _ = try await store.ingest(items: [], cursor: cursor, sourceID: "a", fetchedAt: t0)

        let until = t0.addingTimeInterval(600)
        try await store.deferFetch(sourceID: "a", until: until)

        let stored = try #require(try await store.cursor(forSourceID: "a"))
        #expect(stored.etag == "\"e1\"")
        #expect(stored.lastModified == "lm-1")
        #expect(stored.opaqueCursor == "page-2")
        #expect(stored.retryAfter == until)
    }

    @Test("deferFetch without a prior cursor creates one carrying only retryAfter")
    func deferWithoutCursor() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        try await store.deferFetch(sourceID: "a", until: t0)
        let stored = try #require(try await store.cursor(forSourceID: "a"))
        #expect(stored.etag == nil)
        #expect(stored.retryAfter == t0)
        #expect(try await store.listItems(sourceID: "a", limit: 10, offset: 0).isEmpty)
    }
}

@Suite("Ingestion")
struct IngestTests {
    @Test("Ingest inserts, then updates the same (source, externalID) without duplicating")
    func insertThenUpdate() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let first = makeItem(sourceID: "a", externalID: "x", title: "Original", ingestedAt: t0)
        let summary1 = try await store.ingest(items: [first], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(summary1 == IngestSummary(sourceID: "a", insertedCount: 1, updatedCount: 0, totalProcessed: 1))

        let edited = makeItem(sourceID: "a", externalID: "x", title: "Edited", ingestedAt: t0.addingTimeInterval(hours(5)))
        let summary2 = try await store.ingest(items: [edited], cursor: nil, sourceID: "a", fetchedAt: t0.addingTimeInterval(hours(5)))
        #expect(summary2.insertedCount == 0)
        #expect(summary2.updatedCount == 1)

        let items = try await store.listItems(sourceID: "a", limit: 10, offset: 0)
        #expect(items.count == 1)
        #expect(items.first?.title == "Edited")
        #expect(items.first?.id == first.id)
        #expect(items.first?.ingestedAt == t0, "ingestedAt is first-seen time and must not move on update")
        #expect(try await store.ftsRowCount() == 1)
    }

    @Test("A re-ingested item keeps its original row ID even if the connector computes a different one")
    func updateKeepsExistingID() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        _ = try await store.ingest(items: [makeItem(sourceID: "a", externalID: "x", id: "original-id")], cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [makeItem(sourceID: "a", externalID: "x", id: "other-id", title: "New")], cursor: nil, sourceID: "a", fetchedAt: t0)
        let items = try await store.listItems(sourceID: nil, limit: 10, offset: 0)
        #expect(items.map(\.id) == ["original-id"])
        #expect(items.first?.title == "New")
    }

    @Test("Items, attachments and all fields round-trip; attachments are replaced on update")
    func fieldsAndAttachments() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let item = FeedItem(
            id: "full",
            sourceID: "a",
            externalID: "full-ext",
            canonicalURL: URL(string: "https://a.example.com/full"),
            author: "Ada",
            publishedAt: t0,
            publishedAtFallback: true,
            ingestedAt: t0,
            updatedAt: t0.addingTimeInterval(60),
            title: "Full",
            summary: "Sum",
            sanitizedBody: "Body",
            contentHash: "hash",
            hasRemoteMedia: true,
            isLikelyPartial: true,
            contentWarning: "cw",
            language: "da",
            attachments: [Attachment(id: "att1", itemID: "full", mediaURL: URL(string: "https://a.example.com/1.png")!, kind: .image, altText: "one")]
        )
        _ = try await store.ingest(items: [item], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.item(id: "full") == item)

        let replaced = makeItem(sourceID: "a", externalID: "full-ext", id: "full", attachments: [
            URL(string: "https://a.example.com/2.png")!, URL(string: "https://a.example.com/3.png")!,
        ])
        _ = try await store.ingest(items: [replaced], cursor: nil, sourceID: "a", fetchedAt: t0)
        let reloaded = try #require(try await store.item(id: "full"))
        #expect(Set(reloaded.attachments.map(\.mediaURL.absoluteString)) == ["https://a.example.com/2.png", "https://a.example.com/3.png"])
        #expect(try await store.count("attachments") == 2)
    }

    @Test("Successful ingest stores the cursor and marks the source healthy")
    func ingestStoresCursor() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        try await store.updateSourceHealth(id: "a", health: .failed, lastFetchedAt: nil, errorMessage: "old error")
        let cursor = FetchCursor(sourceID: "a", etag: "\"e2\"", lastModified: "lm-2")
        _ = try await store.ingest(items: [makeItem(sourceID: "a", externalID: "1")], cursor: cursor, sourceID: "a", fetchedAt: t0)
        #expect(try await store.cursor(forSourceID: "a") == cursor)
        let source = try #require(try await store.source(id: "a"))
        #expect(source.health == .healthy)
        #expect(source.lastErrorMessage == nil)
        #expect(source.lastFetchedAt == t0)
    }

    @Test("Cursor is persisted only if the whole item transaction commits")
    func cursorOnlyOnCommit() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let oldCursor = FetchCursor(sourceID: "a", etag: "\"old\"")
        _ = try await store.ingest(items: [], cursor: oldCursor, sourceID: "a", fetchedAt: t0)
        try await store.updateSourceHealth(id: "a", health: .failed, lastFetchedAt: nil, errorMessage: "prior")

        let good = makeItem(sourceID: "a", externalID: "good")
        let bad = makeItem(sourceID: "intruder", externalID: "bad")
        await #expect(throws: GwydionError.self) {
            try await store.ingest(
                items: [good, bad],
                cursor: FetchCursor(sourceID: "a", etag: "\"new\""),
                sourceID: "a",
                fetchedAt: t0.addingTimeInterval(60)
            )
        }

        #expect(try await store.listItems(sourceID: nil, limit: 10, offset: 0).isEmpty, "good item must be rolled back")
        #expect(try await store.ftsRowCount() == 0)
        #expect(try await store.cursor(forSourceID: "a")?.etag == "\"old\"", "cursor must not advance")
        let source = try #require(try await store.source(id: "a"))
        #expect(source.health == .failed, "health must not be reset by a failed transaction")
        #expect(source.lastFetchedAt == t0, "lastFetchedAt must keep the last committed fetch time")
    }

    @Test("Ingest into an unknown source is notFound and writes nothing")
    func unknownSource() async throws {
        let store = try await makeStore()
        await #expect(throws: GwydionError.notFound("Source 'ghost' does not exist.")) {
            try await store.ingest(items: [], cursor: FetchCursor(sourceID: "ghost", etag: "e"), sourceID: "ghost", fetchedAt: t0)
        }
        #expect(try await store.count("fetch_cursors") == 0)
    }

    @Test("listItems orders chronologically and paginates")
    func listItemsOrdering() async throws {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b")])
        _ = try await store.ingest(items: [
            makeItem(sourceID: "a", externalID: "old", id: "i-old", publishedAt: t0.addingTimeInterval(-hours(3))),
            makeItem(sourceID: "a", externalID: "new", id: "i-new", publishedAt: t0),
        ], cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [
            makeItem(sourceID: "b", externalID: "mid", id: "i-mid", publishedAt: t0.addingTimeInterval(-hours(1))),
        ], cursor: nil, sourceID: "b", fetchedAt: t0)

        #expect(try await store.listItems(sourceID: nil, limit: 10, offset: 0).map(\.id) == ["i-new", "i-mid", "i-old"])
        #expect(try await store.listItems(sourceID: nil, limit: 1, offset: 1).map(\.id) == ["i-mid"])
        #expect(try await store.listItems(sourceID: "a", limit: 10, offset: 0).map(\.id) == ["i-new", "i-old"])
        #expect(try await store.items(ids: ["i-old", "missing", "i-new"]).map(\.id) == ["i-old", "i-new"])
    }

    @Test("Item states round-trip and default to unhandled")
    func itemStates() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let item = makeItem(sourceID: "a", externalID: "1")
        _ = try await store.ingest(items: [item], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.itemState(itemID: item.id) == ItemState(itemID: item.id))

        let state = ItemState(itemID: item.id, readAt: t0, savedAt: t0, skippedAt: nil, userOverride: true)
        try await store.saveItemState(state)
        #expect(try await store.itemState(itemID: item.id) == state)
        #expect(try await store.itemStates(itemIDs: [item.id, "other"]) == [item.id: state])
    }

    @Test("countUnreadItems ignores handled items, paused sources and respects the ingest cutoff")
    func countUnread() async throws {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("p", isPaused: true)])
        let early = makeItem(sourceID: "a", externalID: "early", ingestedAt: t0)
        let late = makeItem(sourceID: "a", externalID: "late", ingestedAt: t0.addingTimeInterval(hours(1)))
        let read = makeItem(sourceID: "a", externalID: "read", ingestedAt: t0.addingTimeInterval(hours(1)))
        _ = try await store.ingest(items: [early, late, read], cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [makeItem(sourceID: "p", externalID: "paused", ingestedAt: t0.addingTimeInterval(hours(2)))], cursor: nil, sourceID: "p", fetchedAt: t0)
        try await store.saveItemState(ItemState(itemID: read.id, readAt: t0))

        #expect(try await store.countUnreadItems(ingestedAfter: nil) == 2)
        #expect(try await store.countUnreadItems(ingestedAfter: t0) == 1)
        #expect(try await store.countUnreadItems(ingestedAfter: t0.addingTimeInterval(hours(1))) == 0)
    }
}

@Suite("Edition candidates")
struct EditionCandidateTests {
    @Test("Excludes read, skipped, paused and after-cutoff items; orders publishedAt DESC, ingestedAt DESC, id ASC")
    func candidates() async throws {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("p", isPaused: true)])
        let items = [
            makeItem(sourceID: "a", externalID: "1", id: "i1", publishedAt: t0.addingTimeInterval(-hours(1)), ingestedAt: t0.addingTimeInterval(-hours(2))),
            makeItem(sourceID: "a", externalID: "2", id: "i2", publishedAt: t0.addingTimeInterval(-hours(1)), ingestedAt: t0.addingTimeInterval(-hours(1))),
            makeItem(sourceID: "a", externalID: "3", id: "tie-b", publishedAt: t0.addingTimeInterval(-hours(3)), ingestedAt: t0.addingTimeInterval(-hours(3))),
            makeItem(sourceID: "a", externalID: "4", id: "tie-a", publishedAt: t0.addingTimeInterval(-hours(3)), ingestedAt: t0.addingTimeInterval(-hours(3))),
            makeItem(sourceID: "a", externalID: "5", id: "read", publishedAt: t0.addingTimeInterval(-hours(0.5)), ingestedAt: t0.addingTimeInterval(-hours(4))),
            makeItem(sourceID: "a", externalID: "6", id: "skipped", publishedAt: t0.addingTimeInterval(-hours(0.5)), ingestedAt: t0.addingTimeInterval(-hours(4))),
            makeItem(sourceID: "a", externalID: "7", id: "saved", publishedAt: t0.addingTimeInterval(-hours(2)), ingestedAt: t0.addingTimeInterval(-hours(4))),
            makeItem(sourceID: "a", externalID: "8", id: "late", publishedAt: t0, ingestedAt: t0.addingTimeInterval(1)),
            makeItem(sourceID: "a", externalID: "9", id: "at-cutoff", publishedAt: t0.addingTimeInterval(-hours(10)), ingestedAt: t0),
            makeItem(sourceID: "a", externalID: "10", id: "ancient", publishedAt: t0.addingTimeInterval(-hours(48)), ingestedAt: t0.addingTimeInterval(-hours(4))),
        ]
        _ = try await store.ingest(items: items, cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(
            items: [makeItem(sourceID: "p", externalID: "x", id: "paused", publishedAt: t0, ingestedAt: t0.addingTimeInterval(-hours(1)))],
            cursor: nil, sourceID: "p", fetchedAt: t0
        )
        try await store.saveItemState(ItemState(itemID: "read", readAt: t0))
        try await store.saveItemState(ItemState(itemID: "skipped", skippedAt: t0))
        try await store.saveItemState(ItemState(itemID: "saved", savedAt: t0))

        let all = try await store.listEditionCandidates(ingestedAtOrBefore: t0, publishedOnOrAfter: nil)
        #expect(all.map(\.id) == ["i2", "i1", "saved", "tie-a", "tie-b", "at-cutoff", "ancient"])

        let windowed = try await store.listEditionCandidates(
            ingestedAtOrBefore: t0,
            publishedOnOrAfter: t0.addingTimeInterval(-hours(10))
        )
        #expect(windowed.map(\.id) == ["i2", "i1", "saved", "tie-a", "tie-b", "at-cutoff"], "window start is inclusive")
    }
}

@Suite("Full-text search")
struct SearchTests {
    private func seededStore() async throws -> GwydionStore {
        let store = try await makeStore(sources: [makeSource("a", title: "Alpha Weekly"), makeSource("b", title: "Beta Daily")])
        _ = try await store.ingest(items: [
            makeItem(sourceID: "a", externalID: "1", id: "swift", title: "Swift Concurrency Deep Dive", author: "Grace Hopper",
                     body: "Actors isolate mutable state.", publishedAt: t0.addingTimeInterval(-hours(1))),
            makeItem(sourceID: "a", externalID: "2", id: "cpp", title: "Generic Programming", author: "Bjarne",
                     body: "C++ templates and \"concepts\" compared.", publishedAt: t0.addingTimeInterval(-hours(30))),
        ], cursor: nil, sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [
            makeItem(sourceID: "b", externalID: "3", id: "sqlite", title: "SQLite FTS5 Notes", author: "Richard",
                     body: "Concurrency in WAL mode and full-text search.", publishedAt: t0.addingTimeInterval(-hours(5))),
        ], cursor: nil, sourceID: "b", fetchedAt: t0)
        return store
    }

    @Test("Finds items by title, body and author, including prefixes and source title")
    func findsByField() async throws {
        let store = try await seededStore()
        #expect(try await store.search(SearchQuery(text: "deep dive")).map(\.id) == ["swift"])
        #expect(try await store.search(SearchQuery(text: "templates")).map(\.id) == ["cpp"])
        #expect(try await store.search(SearchQuery(text: "hopper")).map(\.id) == ["swift"])
        #expect(try await store.search(SearchQuery(text: "Concur")).map(\.id).sorted() == ["sqlite", "swift"])
        #expect(Set(try await store.search(SearchQuery(text: "Beta Daily")).map(\.id)) == ["sqlite"])
        let result = try #require(try await store.search(SearchQuery(text: "actors")).first)
        #expect(result.sourceTitle == "Alpha Weekly")
        #expect(result.snippet.contains("Actors"))
    }

    @Test("Punctuation, quotes and FTS operators never throw", arguments: [
        "C++", "\"concepts\"", "say \"hello", "\"", "\"\"", "AND", "OR NOT", "NEAR(a b)", "title:swift", "a*b", "*", "-", "^start",
        "(unbalanced", "c'est", "50%", "a;DROP TABLE items;--", "🙂", "",  "   ",
    ])
    func hostileQueries(_ text: String) async throws {
        let store = try await seededStore()
        _ = try await store.search(SearchQuery(text: text))
        #expect(try await store.count("items") == 3)
    }

    @Test("C++ and quoted phrases still match their items")
    func punctuationMatches() async throws {
        let store = try await seededStore()
        #expect(try await store.search(SearchQuery(text: "C++")).map(\.id).contains("cpp"))
        #expect(try await store.search(SearchQuery(text: "\"concepts\"")).map(\.id) == ["cpp"])
    }

    @Test("Blank queries return no results")
    func blank() async throws {
        let store = try await seededStore()
        #expect(try await store.search(SearchQuery(text: "  ")).isEmpty)
    }

    @Test("Source and date filters narrow results")
    func filters() async throws {
        let store = try await seededStore()
        #expect(try await store.search(SearchQuery(text: "concurrency", sourceID: "b")).map(\.id) == ["sqlite"])
        #expect(try await store.search(SearchQuery(text: "concurrency", fromDate: t0.addingTimeInterval(-hours(2)))).map(\.id) == ["swift"])
        #expect(try await store.search(SearchQuery(text: "concurrency", toDate: t0.addingTimeInterval(-hours(2)))).map(\.id) == ["sqlite"])
        #expect(try await store.search(SearchQuery(text: "concurrency", sourceID: "a", toDate: t0.addingTimeInterval(-hours(2)))).isEmpty)
        #expect(try await store.search(SearchQuery(text: "concurrency", limit: 1)).count == 1)
        #expect(try await store.search(SearchQuery(text: "concurrency", limit: 10, offset: 2)).isEmpty)
    }

    @Test("Updating an item re-indexes it")
    func reindexOnUpdate() async throws {
        let store = try await seededStore()
        _ = try await store.ingest(items: [
            makeItem(sourceID: "a", externalID: "1", title: "Completely Renamed", author: "Grace Hopper", body: "New body"),
        ], cursor: nil, sourceID: "a", fetchedAt: t0)
        #expect(try await store.search(SearchQuery(text: "Renamed")).map(\.id) == ["swift"])
        #expect(try await store.search(SearchQuery(text: "Actors")).isEmpty)
        #expect(try await store.ftsRowCount() == 3)
    }
}

@Suite("Deletion cascades")
struct CascadeTests {
    private struct Fixture {
        let store: GwydionStore
        let keep: FeedItem
        let doomed: FeedItem
        let other: FeedItem
    }

    private func fixture() async throws -> Fixture {
        let store = try await makeStore(sources: [makeSource("a"), makeSource("b")])
        let keep = makeItem(sourceID: "a", externalID: "keep", attachments: [URL(string: "https://a.example.com/k.png")!])
        let doomed = makeItem(sourceID: "a", externalID: "doomed", attachments: [URL(string: "https://a.example.com/d.png")!])
        let other = makeItem(sourceID: "b", externalID: "other", attachments: [URL(string: "https://b.example.com/o.png")!])
        _ = try await store.ingest(items: [keep, doomed], cursor: FetchCursor(sourceID: "a", etag: "ea"), sourceID: "a", fetchedAt: t0)
        _ = try await store.ingest(items: [other], cursor: FetchCursor(sourceID: "b", etag: "eb"), sourceID: "b", fetchedAt: t0)
        for item in [keep, doomed, other] {
            try await store.saveItemState(ItemState(itemID: item.id, savedAt: t0))
        }
        let edition = Edition(id: "ed", title: "E", createdAt: t0, cutoffAt: t0, timezoneIdentifier: "UTC")
        try await store.saveEditionSnapshot(EditionSnapshot(edition: edition, entries: [keep, doomed, other].enumerated().map {
            EditionEntry(editionID: "ed", itemID: $1.id, position: $0)
        }))
        try await store.upsertBookmark(Bookmark(id: "bm-doomed", itemID: doomed.id, url: doomed.canonicalURL!, title: "Doomed", sourceTitle: "A", savedAt: t0))
        try await store.upsertBookmark(Bookmark(id: "bm-other", itemID: other.id, url: other.canonicalURL!, title: "Other", sourceTitle: "B", savedAt: t0))
        return Fixture(store: store, keep: keep, doomed: doomed, other: other)
    }

    @Test("Deleting an item removes its attachments, state, edition entries and FTS row")
    func deleteItem() async throws {
        let f = try await fixture()
        try await f.store.deleteItem(id: f.doomed.id)
        let id: SQLiteValue = .text(f.doomed.id)
        #expect(try await f.store.item(id: f.doomed.id) == nil)
        #expect(try await f.store.count("attachments", where: "item_id = ?", [id]) == 0)
        #expect(try await f.store.count("item_states", where: "item_id = ?", [id]) == 0)
        #expect(try await f.store.count("edition_entries", where: "item_id = ?", [id]) == 0)
        #expect(try await f.store.count("items_fts", where: "item_id = ?", [id]) == 0)
        #expect(try await f.store.ftsRowCount() == 2)
        #expect(try await f.store.count("attachments") == 2)
        #expect(try await f.store.activeEdition()?.entries.map(\.itemID) == [f.keep.id, f.other.id])
        let bookmark = try #require(try await f.store.bookmark(id: "bm-doomed"))
        #expect(bookmark.itemID == nil)
    }

    @Test("Removing a source cascades to items, attachments, states, cursors, edition entries and FTS rows")
    func removeSource() async throws {
        let f = try await fixture()
        try await f.store.removeSource(id: "a")
        #expect(try await f.store.source(id: "a") == nil)
        #expect(try await f.store.count("items", where: "source_id = 'a'") == 0)
        #expect(try await f.store.count("attachments") == 1)
        #expect(try await f.store.count("item_states") == 1)
        #expect(try await f.store.count("edition_entries") == 1)
        #expect(try await f.store.ftsRowCount() == 1)
        #expect(try await f.store.cursor(forSourceID: "a") == nil)
        #expect(try await f.store.cursor(forSourceID: "b")?.etag == "eb")
        #expect(try await f.store.search(SearchQuery(text: "doomed")).isEmpty)
        #expect(try await f.store.search(SearchQuery(text: "other")).map(\.id) == [f.other.id])
    }

    @Test("Bookmarks survive source removal with item_id nulled")
    func bookmarksSurvive() async throws {
        let f = try await fixture()
        try await f.store.removeSource(id: "a")
        let bookmarks = try await f.store.listBookmarks()
        #expect(bookmarks.count == 2)
        let doomed = try #require(bookmarks.first { $0.id == "bm-doomed" })
        #expect(doomed.itemID == nil)
        #expect(doomed.title == "Doomed")
        #expect(doomed.url == f.doomed.canonicalURL)
        #expect(bookmarks.first { $0.id == "bm-other" }?.itemID == f.other.id)
    }
}

@Suite("Edition repository")
struct EditionRepositoryTests {
    @Test("Snapshots persist ordered entries; updates and removals are scoped to the edition")
    func snapshotLifecycle() async throws {
        let store = try await makeStore(sources: [makeSource("a")])
        let items = (0..<3).map { makeItem(sourceID: "a", externalID: "\($0)") }
        _ = try await store.ingest(items: items, cursor: nil, sourceID: "a", fetchedAt: t0)
        let edition = Edition(id: "ed1", title: "Mon", createdAt: t0, cutoffAt: t0, timezoneIdentifier: "Europe/Copenhagen", omittedCount: 4)
        let snapshot = EditionSnapshot(edition: edition, entries: items.enumerated().map { index, item in
            EditionEntry(editionID: "ed1", itemID: item.id, position: index, isFiltered: index == 2, filterExplanation: index == 2 ? "muted" : nil)
        })
        try await store.saveEditionSnapshot(snapshot)
        #expect(try await store.activeEdition() == snapshot)

        try await store.updateEditionEntry(editionID: "ed1", itemID: items[2].id, completionState: .read, isFiltered: nil, filterExplanation: nil)
        var loaded = try #require(try await store.activeEdition())
        #expect(loaded.entries[2].completionState == .read)
        #expect(loaded.entries[2].isFiltered, "isFiltered nil must leave the filter flag untouched")
        #expect(loaded.entries[2].filterExplanation == "muted")

        try await store.updateEditionEntry(editionID: "ed1", itemID: items[2].id, completionState: .read, isFiltered: false, filterExplanation: nil)
        loaded = try #require(try await store.activeEdition())
        #expect(!loaded.entries[2].isFiltered)

        try await store.removeEditionEntries(editionID: "ed1", missingItemIDs: [items[1].id])
        loaded = try #require(try await store.activeEdition())
        #expect(loaded.entries.map(\.itemID) == [items[0].id, items[2].id])
        #expect(loaded.entries.map(\.position) == [0, 2])

        try await store.setEditionStatus(editionID: "ed1", status: .completed)
        #expect(try await store.activeEdition() == nil)
    }
}

@Suite("Bookmarks")
struct BookmarkRepositoryTests {
    @Test("Bookmarks round-trip tags and notes and upsert by URL")
    func roundTrip() async throws {
        let store = try await makeStore()
        let url = URL(string: "https://example.com/article")!
        let bookmark = Bookmark(id: "b1", url: url, title: "Article", sourceTitle: "Example", tags: ["swift", "æøå"], notes: "line1\nline2", savedAt: t0, excerpt: "ex")
        try await store.upsertBookmark(bookmark)
        #expect(try await store.bookmark(id: "b1") == bookmark)

        var edited = bookmark
        edited.notes = "changed"
        edited.tags = []
        try await store.upsertBookmark(edited)
        #expect(try await store.listBookmarks() == [edited])

        try await store.removeBookmark(id: "b1")
        #expect(try await store.listBookmarks().isEmpty)
    }
}
