import Foundation
import Testing
import GwydionCore
@testable import GwydionStorage

/// Migration v5 (issue #17): repost/reply flags on items and the filter action on edition entries.
@Suite("Smart filter storage (migration v5)")
struct SmartFilterStorageTests {
    @Test("Upgrading a v3 database backfills repost/reply flags and filter actions from stored data")
    func upgradeFromV3() async throws {
        let database = try SQLiteDatabase(path: ":memory:")
        try await GwydionMigrations.apply(to: database, migrations: GwydionMigrations.all.filter { $0.version <= 4 })
        #expect(try await GwydionMigrations.currentVersion(of: database) == 3)

        try await database.executeScript("""
            INSERT INTO sources (id, feed_url, title, provider) VALUES ('s', 'https://s.example.com/feed', 'S', 'mastodon');
            INSERT INTO items (id, source_id, external_id, published_at, ingested_at, title, summary, sanitized_body, content_hash, attribution)
            VALUES
              ('boost', 's', '1', 10, 10, '', '', 'b', 'h1', 'Boosted by Alice (@alice)'),
              ('repost', 's', '2', 10, 10, '', '', 'r', 'h2', 'Reposted by @bob.example.com'),
              ('reply', 's', '3', 10, 10, '', '', 'y', 'h3', 'Reply to @carol.example.com'),
              ('plain', 's', '4', 10, 10, 'Plain', '', 'p', 'h4', NULL);
            INSERT INTO editions (id, title, created_at, cutoff_at, timezone_identifier, status, policy_version)
            VALUES ('ed', 'Old', 1, 1, 'UTC', 'active', 'edition-v1');
            INSERT INTO edition_entries (edition_id, item_id, position, is_filtered, filter_explanation)
            VALUES ('ed', 'boost', 0, 1, 'muted-keyword:x'), ('ed', 'repost', 1, 0, 'muted-keyword:y'), ('ed', 'plain', 2, 0, NULL);
            """)

        try await GwydionMigrations.apply(to: database)
        #expect(try await GwydionMigrations.currentVersion(of: database) == GwydionMigrations.all.map(\.version).max())

        let store = GwydionStore(database: database)
        let items = Dictionary(uniqueKeysWithValues: try await store.items(ids: ["boost", "repost", "reply", "plain"]).map { ($0.id, $0) })
        #expect(items["boost"]?.isRepost == true)
        #expect(items["repost"]?.isRepost == true)
        #expect(items["reply"]?.isReply == true)
        #expect(items["reply"]?.isRepost == false)
        #expect(items["plain"].map { !$0.isRepost && !$0.isReply } == true)

        let entries = try #require(try await store.activeEdition()).entries
        #expect(entries.map(\.filterAction) == [.moveToFiltered, nil, nil],
                "only Filtered entries can be backfilled; label vs collapse was never stored")
    }

    @Test("Repost and reply flags round-trip through insert and update")
    func flagsRoundTrip() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let base = makeItem(sourceID: "s", externalID: "1")
        func with(repost: Bool, reply: Bool) -> FeedItem {
            FeedItem(
                id: base.id, sourceID: base.sourceID, externalID: base.externalID, canonicalURL: base.canonicalURL,
                publishedAt: base.publishedAt, ingestedAt: base.ingestedAt, title: base.title, summary: base.summary,
                sanitizedBody: base.sanitizedBody, contentHash: base.contentHash, isRepost: repost, isReply: reply
            )
        }
        _ = try await store.ingest(items: [with(repost: true, reply: true)], cursor: nil, sourceID: "s", fetchedAt: t0)
        var loaded = try #require(try await store.item(id: base.id))
        #expect(loaded.isRepost && loaded.isReply)

        _ = try await store.ingest(items: [with(repost: false, reply: true)], cursor: nil, sourceID: "s", fetchedAt: t0)
        loaded = try #require(try await store.item(id: base.id))
        #expect(!loaded.isRepost && loaded.isReply)
    }

    @Test("Entry filter actions persist; restoring clears them and moving to Filtered records moveToFiltered")
    func entryFilterAction() async throws {
        let store = try await makeStore(sources: [makeSource("s")])
        let items = (0..<3).map { makeItem(sourceID: "s", externalID: "\($0)", publishedAt: t0.addingTimeInterval(-Double($0))) }
        _ = try await store.ingest(items: items, cursor: nil, sourceID: "s", fetchedAt: t0)
        let edition = Edition(id: "ed1", title: "T", createdAt: t0, cutoffAt: t0, timezoneIdentifier: "UTC", status: .active, policyVersion: "edition-v2")
        let entries = [
            EditionEntry(editionID: "ed1", itemID: items[0].id, position: 0, filterExplanation: "repost", filterAction: .label),
            EditionEntry(editionID: "ed1", itemID: items[1].id, position: 1, filterExplanation: "content-warning", filterAction: .collapse),
            EditionEntry(editionID: "ed1", itemID: items[2].id, position: 2, isFiltered: true, filterExplanation: "reply", filterAction: .moveToFiltered),
        ]
        try await store.saveEditionSnapshot(EditionSnapshot(edition: edition, entries: entries))
        var loaded = try #require(try await store.activeEdition())
        #expect(loaded.entries.map(\.filterAction) == [.label, .collapse, .moveToFiltered])

        try await store.updateEditionEntry(editionID: "ed1", itemID: items[2].id, completionState: .unread, isFiltered: false, filterExplanation: nil)
        try await store.updateEditionEntry(editionID: "ed1", itemID: items[1].id, completionState: .read, isFiltered: nil, filterExplanation: nil)
        try await store.updateEditionEntry(editionID: "ed1", itemID: items[0].id, completionState: .unread, isFiltered: true, filterExplanation: "repost")
        loaded = try #require(try await store.activeEdition())
        #expect(loaded.entries.map(\.filterAction) == [.moveToFiltered, .collapse, nil])
        #expect(loaded.entries[2].filterExplanation == nil)
    }
}
