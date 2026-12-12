import Foundation
import GwydionCore

public final class GwydionStore: SourceRepository, ItemRepository, AccountRepository, EditionRepository, BookmarkRepository, FullTextSearchRepository, Sendable {
    public let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public static func open(path: String) async throws -> GwydionStore {
        let db = try SQLiteDatabase(path: path)
        try await GwydionMigrations.apply(to: db)
        return GwydionStore(database: db)
    }

    public static func openInMemory() async throws -> GwydionStore {
        try await open(path: ":memory:")
    }

    // MARK: - SourceRepository

    public func listSources() async throws -> [Source] {
        let rows = try await database.query(
            "SELECT * FROM sources ORDER BY group_name ASC, title ASC;"
        )
        return rows.compactMap(mapSource)
    }

    public func source(id: String) async throws -> Source? {
        let rows = try await database.query(
            "SELECT * FROM sources WHERE id = ? LIMIT 1;",
            bindings: [.text(id)]
        )
        return rows.first.flatMap(mapSource)
    }

    public func upsertSource(_ source: Source) async throws {
        try await database.execute(
            """
            INSERT INTO sources (
                id, account_id, feed_url, site_url, title, group_name, provider,
                is_paused, health, last_fetched_at, last_error_message, capabilities
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                account_id = excluded.account_id,
                feed_url = excluded.feed_url,
                site_url = excluded.site_url,
                title = excluded.title,
                group_name = excluded.group_name,
                provider = excluded.provider,
                is_paused = excluded.is_paused,
                health = excluded.health,
                last_fetched_at = excluded.last_fetched_at,
                last_error_message = excluded.last_error_message,
                capabilities = excluded.capabilities;
            """,
            bindings: [
                .text(source.id),
                source.accountID.map { .text($0) } ?? .null,
                .text(source.feedURL.absoluteString),
                source.siteURL.map { .text($0.absoluteString) } ?? .null,
                .text(source.title),
                .text(source.groupName),
                .text(source.provider.rawValue),
                .integer(source.isPaused ? 1 : 0),
                .text(source.health.rawValue),
                source.lastFetchedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                source.lastErrorMessage.map { .text($0) } ?? .null,
                .integer(Int64(source.capabilities.rawValue)),
            ]
        )
    }

    public func updateSourceHealth(
        id: String,
        health: SourceHealth,
        lastFetchedAt: Date?,
        errorMessage: String?
    ) async throws {
        try await database.execute(
            """
            UPDATE sources
            SET health = ?,
                last_fetched_at = COALESCE(?, last_fetched_at),
                last_error_message = ?
            WHERE id = ?;
            """,
            bindings: [
                .text(health.rawValue),
                lastFetchedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                errorMessage.map { .text($0) } ?? .null,
                .text(id),
            ]
        )
    }

    public func setSourcePaused(id: String, isPaused: Bool) async throws {
        try await database.execute(
            "UPDATE sources SET is_paused = ? WHERE id = ?;",
            bindings: [.integer(isPaused ? 1 : 0), .text(id)]
        )
    }

    // MARK: - Image cache purging (issue #16)

    /// Most displaced image URLs remembered per source (issue #27); older ones are left to the cache's LRU eviction.
    static let displacedMediaLimit = 2_000

    /// Image and preview URLs of every attachment of a source's items. Read these before
    /// `removeSource(id:)` and pass them to the image pipeline's `purge(urls:)` so cached media is
    /// removed with the source. URLs still referenced by another source's items are excluded.
    public func cachedMediaURLs(forSourceID sourceID: String) async throws -> [URL] {
        try await exclusiveMediaURLs(where: "i.source_id = ?", displacedScope: "d.source_id = ?", bindings: [.text(sourceID)])
    }

    /// As `cachedMediaURLs(forSourceID:)`, for every source of an account (`removeAccount(id:)`).
    public func cachedMediaURLs(forAccountID accountID: String) async throws -> [URL] {
        try await exclusiveMediaURLs(
            where: "i.source_id IN (SELECT id FROM sources WHERE account_id = ?)",
            displacedScope: "d.source_id IN (SELECT id FROM sources WHERE account_id = ?)",
            bindings: [.text(accountID)]
        )
    }

    /// `scope` selects the items (alias `i`); `displacedScope` selects the same sources' displaced URLs (alias `d`,
    /// issue #27). Both take `bindings`.
    private func exclusiveMediaURLs(where scope: String, displacedScope: String, bindings: [SQLiteValue]) async throws -> [URL] {
        let rows = try await database.query(
            """
            SELECT DISTINCT a.media_url AS url FROM attachments a JOIN items i ON i.id = a.item_id WHERE \(scope)
            UNION
            SELECT DISTINCT a.preview_url AS url FROM attachments a JOIN items i ON i.id = a.item_id
                WHERE \(scope) AND a.preview_url IS NOT NULL
            UNION
            SELECT DISTINCT d.url AS url FROM displaced_media d WHERE \(displacedScope);
            """,
            bindings: bindings + bindings + bindings
        )
        let candidates = Set(rows.compactMap { $0.string("url") })
        guard !candidates.isEmpty else { return [] }
        let scopedItems = "SELECT i.id FROM items i WHERE \(scope)"
        let shared = try await database.query(
            """
            SELECT DISTINCT a.media_url AS url FROM attachments a WHERE a.item_id NOT IN (\(scopedItems))
            UNION
            SELECT DISTINCT a.preview_url AS url FROM attachments a
                WHERE a.item_id NOT IN (\(scopedItems)) AND a.preview_url IS NOT NULL;
            """,
            bindings: bindings + bindings
        )
        let stillUsed = Set(shared.compactMap { $0.string("url") })
        return candidates.subtracting(stillUsed).sorted().compactMap(URL.init(string:))
    }

    public func removeSource(id: String) async throws {
        try await database.transaction { db in
            // Foreign keys with ON DELETE CASCADE remove items, attachments, cursors,
            // item_states, and edition_entries; trigger removes items_fts rows.
            try db.execute("DELETE FROM sources WHERE id = ?;", bindings: [.text(id)])
        }
    }

    public func cursor(forSourceID sourceID: String) async throws -> FetchCursor? {
        let rows = try await database.query(
            "SELECT * FROM fetch_cursors WHERE source_id = ? LIMIT 1;",
            bindings: [.text(sourceID)]
        )
        guard let row = rows.first else { return nil }
        return FetchCursor(
            sourceID: sourceID,
            opaqueCursor: row.string("opaque_cursor"),
            etag: row.string("etag"),
            lastModified: row.string("last_modified"),
            retryAfter: row.double("retry_after").map { Date(timeIntervalSince1970: $0) }
        )
    }

    public func deferFetch(sourceID: String, until: Date) async throws {
        try await database.execute(
            """
            INSERT INTO fetch_cursors (source_id, retry_after) VALUES (?, ?)
            ON CONFLICT(source_id) DO UPDATE SET retry_after = excluded.retry_after;
            """,
            bindings: [.text(sourceID), .double(until.timeIntervalSince1970)]
        )
    }

    // MARK: - ItemRepository

    public func ingest(
        items: [FeedItem],
        cursor: FetchCursor?,
        sourceID: String,
        fetchedAt: Date
    ) async throws -> IngestSummary {
        guard let source = try await source(id: sourceID) else {
            throw GwydionError.notFound("Source '\(sourceID)' does not exist.")
        }

        let sourceTitle = source.title
        let (inserted, updated) = try await database.transaction { db -> (Int, Int) in
            var inserted = 0
            var updated = 0
            for item in items {
                guard item.sourceID == sourceID else {
                    throw GwydionError.storage("Item sourceID '\(item.sourceID)' does not match ingest sourceID '\(sourceID)'.")
                }
                let existing = try db.query(
                    "SELECT * FROM items WHERE source_id = ? AND external_id = ? LIMIT 1;",
                    bindings: [.text(item.sourceID), .text(item.externalID)]
                )
                let targetID: String
                var previous: [SQLiteRow] = []
                if let existingRow = existing.first, let existingID = existingRow.string("id") {
                    targetID = existingID
                    updated += 1
                    previous = try db.query(
                        "SELECT * FROM attachments WHERE item_id = ? ORDER BY position ASC, rowid ASC;",
                        bindings: [.text(targetID)]
                    )
                    // Most of a refetched feed is unchanged. When the stored item, its attachments and its search
                    // row already hold exactly what this ingest would write, skip the rewrite: replacing the FTS row
                    // made re-ingesting an unchanged feed slower than the first insert (issue #51).
                    if let ftsRowID = existingRow.int64("fts_rowid"),
                       Self.storedItem(existingRow, matches: item),
                       Self.storedAttachments(previous, match: item.attachments),
                       try Self.storedSearchRow(in: db, rowID: ftsRowID, matches: item, sourceTitle: sourceTitle)
                    {
                        continue
                    }
                    try db.execute(
                        """
                        UPDATE items SET
                            canonical_url = ?,
                            author = ?,
                            published_at = ?,
                            published_at_fallback = ?,
                            updated_at = ?,
                            title = ?,
                            summary = ?,
                            sanitized_body = ?,
                            content_hash = ?,
                            has_remote_media = ?,
                            is_likely_partial = ?,
                            content_warning = ?,
                            language = ?,
                            attribution = ?,
                            is_repost = ?,
                            is_reply = ?
                        WHERE id = ?;
                        """,
                        bindings: [
                            item.canonicalURL.map { .text($0.absoluteString) } ?? .null,
                            item.author.map { .text($0) } ?? .null,
                            .double(item.publishedAt.timeIntervalSince1970),
                            .integer(item.publishedAtFallback ? 1 : 0),
                            item.updatedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                            .text(item.title),
                            .text(item.summary),
                            .text(item.sanitizedBody),
                            .text(item.contentHash),
                            .integer(item.hasRemoteMedia ? 1 : 0),
                            .integer(item.isLikelyPartial ? 1 : 0),
                            item.contentWarning.map { .text($0) } ?? .null,
                            item.language.map { .text($0) } ?? .null,
                            item.attribution.map { .text($0) } ?? .null,
                            .integer(item.isRepost ? 1 : 0),
                            .integer(item.isReply ? 1 : 0),
                            .text(targetID),
                        ]
                    )
                } else {
                    targetID = item.id
                    inserted += 1
                    try db.execute(
                        """
                        INSERT INTO items (
                            id, source_id, external_id, canonical_url, author,
                            published_at, published_at_fallback, ingested_at, updated_at,
                            title, summary, sanitized_body, content_hash,
                            has_remote_media, is_likely_partial, content_warning, language, attribution,
                            is_repost, is_reply
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(targetID),
                            .text(item.sourceID),
                            .text(item.externalID),
                            item.canonicalURL.map { .text($0.absoluteString) } ?? .null,
                            item.author.map { .text($0) } ?? .null,
                            .double(item.publishedAt.timeIntervalSince1970),
                            .integer(item.publishedAtFallback ? 1 : 0),
                            .double(item.ingestedAt.timeIntervalSince1970),
                            item.updatedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                            .text(item.title),
                            .text(item.summary),
                            .text(item.sanitizedBody),
                            .text(item.contentHash),
                            .integer(item.hasRemoteMedia ? 1 : 0),
                            .integer(item.isLikelyPartial ? 1 : 0),
                            item.contentWarning.map { .text($0) } ?? .null,
                            item.language.map { .text($0) } ?? .null,
                            item.attribution.map { .text($0) } ?? .null,
                            .integer(item.isRepost ? 1 : 0),
                            .integer(item.isReply ? 1 : 0),
                        ]
                    )
                }

                // Replace attachments for this item inside the same transaction. Image URLs the new set no
                // longer uses are remembered for the source, so removing it later purges them from the
                // image cache as well (issue #27).
                let previousURLs = Set(previous.flatMap { [$0.string("media_url"), $0.string("preview_url")] }.compactMap { $0 })
                let currentURLs = Set(item.attachments.flatMap { [$0.mediaURL.absoluteString, $0.previewURL?.absoluteString] }.compactMap { $0 })
                let displaced = previousURLs.subtracting(currentURLs).sorted()
                for url in displaced {
                    try db.execute(
                        "INSERT OR IGNORE INTO displaced_media (source_id, url) VALUES (?, ?);",
                        bindings: [.text(item.sourceID), .text(url)]
                    )
                }
                if !displaced.isEmpty {
                    // Bounded: a feed that rewrites image URLs on every fetch cannot grow this without limit.
                    try db.execute(
                        """
                        DELETE FROM displaced_media WHERE source_id = ? AND rowid NOT IN (
                            SELECT rowid FROM displaced_media WHERE source_id = ? ORDER BY rowid DESC LIMIT ?
                        );
                        """,
                        bindings: [.text(item.sourceID), .text(item.sourceID), .integer(Int64(Self.displacedMediaLimit))]
                    )
                }
                try db.execute("DELETE FROM attachments WHERE item_id = ?;", bindings: [.text(targetID)])
                for (position, attachment) in item.attachments.enumerated() {
                    try db.execute(
                        """
                        INSERT OR IGNORE INTO attachments
                            (id, item_id, media_url, kind, alt_text, preview_url, width, height, position, mime_type, duration_seconds, loops)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(attachment.id),
                            .text(targetID),
                            .text(attachment.mediaURL.absoluteString),
                            .text(attachment.kind.rawValue),
                            attachment.altText.map { .text($0) } ?? .null,
                            attachment.previewURL.map { .text($0.absoluteString) } ?? .null,
                            attachment.width.map { .integer(Int64($0)) } ?? .null,
                            attachment.height.map { .integer(Int64($0)) } ?? .null,
                            .integer(Int64(position)),
                            attachment.mimeType.map { .text($0) } ?? .null,
                            attachment.durationSeconds.map { .double($0) } ?? .null,
                            .integer(attachment.loops ? 1 : 0),
                        ]
                    )
                }

                // Synchronize FTS5 inside the transaction. FTS rows are addressed by rowid (stored in
                // items.fts_rowid): `item_id` is UNINDEXED, so deleting by it scanned the whole index
                // per item and made ingest quadratic (issue #10, migration v3).
                if let oldRowID = existing.first?.int64("fts_rowid") {
                    try db.execute("DELETE FROM items_fts WHERE rowid = ?;", bindings: [.integer(oldRowID)])
                }
                try db.execute(
                    "INSERT INTO items_fts (item_id, title, author, sanitized_body, source_title) VALUES (?, ?, ?, ?, ?);",
                    bindings: [
                        .text(targetID),
                        .text(item.title),
                        .text(item.author ?? ""),
                        .text(item.sanitizedBody),
                        .text(sourceTitle),
                    ]
                )
                try db.execute(
                    "UPDATE items SET fts_rowid = ? WHERE id = ?;",
                    bindings: [.integer(db.lastInsertRowID()), .text(targetID)]
                )
            }

            // Store fetch cursor ONLY after all items succeed in the same transaction.
            if let cursor {
                try db.execute(
                    """
                    INSERT INTO fetch_cursors (source_id, opaque_cursor, etag, last_modified, retry_after)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(source_id) DO UPDATE SET
                        opaque_cursor = excluded.opaque_cursor,
                        etag = excluded.etag,
                        last_modified = excluded.last_modified,
                        retry_after = excluded.retry_after;
                    """,
                    bindings: [
                        .text(sourceID),
                        cursor.opaqueCursor.map { .text($0) } ?? .null,
                        cursor.etag.map { .text($0) } ?? .null,
                        cursor.lastModified.map { .text($0) } ?? .null,
                        cursor.retryAfter.map { .double($0.timeIntervalSince1970) } ?? .null,
                    ]
                )
            }

            try db.execute(
                "UPDATE sources SET health = 'healthy', last_fetched_at = ?, last_error_message = NULL WHERE id = ?;",
                bindings: [.double(fetchedAt.timeIntervalSince1970), .text(sourceID)]
            )
            return (inserted, updated)
        }

        return IngestSummary(
            sourceID: sourceID,
            insertedCount: inserted,
            updatedCount: updated,
            totalProcessed: items.count
        )
    }

    /// The stored `items` row holds exactly the values `ingest` would write for `item` (every column the update sets).
    static func storedItem(_ row: SQLiteRow, matches item: FeedItem) -> Bool {
        sameText(row.string("canonical_url"), item.canonicalURL?.absoluteString)
            && sameText(row.string("author"), item.author)
            && row.double("published_at") == item.publishedAt.timeIntervalSince1970
            && row.bool("published_at_fallback") == item.publishedAtFallback
            && row.double("updated_at") == item.updatedAt?.timeIntervalSince1970
            && sameText(row.string("title"), item.title)
            && sameText(row.string("summary"), item.summary)
            && sameText(row.string("sanitized_body"), item.sanitizedBody)
            && sameText(row.string("content_hash"), item.contentHash)
            && row.bool("has_remote_media") == item.hasRemoteMedia
            && row.bool("is_likely_partial") == item.isLikelyPartial
            && sameText(row.string("content_warning"), item.contentWarning)
            && sameText(row.string("language"), item.language)
            && sameText(row.string("attribution"), item.attribution)
            && row.bool("is_repost") == item.isRepost
            && row.bool("is_reply") == item.isReply
    }

    /// The stored attachment rows (in position order) are exactly the rows `ingest` would insert for `attachments`.
    static func storedAttachments(_ rows: [SQLiteRow], match attachments: [Attachment]) -> Bool {
        guard rows.count == attachments.count else { return false }
        for (position, (row, attachment)) in zip(rows, attachments).enumerated() {
            guard sameText(row.string("id"), attachment.id),
                  sameText(row.string("media_url"), attachment.mediaURL.absoluteString),
                  sameText(row.string("kind"), attachment.kind.rawValue),
                  sameText(row.string("alt_text"), attachment.altText),
                  sameText(row.string("preview_url"), attachment.previewURL?.absoluteString),
                  row.int("width") == attachment.width,
                  row.int("height") == attachment.height,
                  row.int("position") == position,
                  sameText(row.string("mime_type"), attachment.mimeType),
                  row.double("duration_seconds") == attachment.durationSeconds,
                  row.bool("loops") == attachment.loops
            else { return false }
        }
        return true
    }

    /// Byte-exact text comparison: Swift's `==` treats canonically equivalent strings (a composed and a decomposed
    /// "é") as equal, but `ingest` stores exact bytes, so a refetch that only changes the normalisation must still
    /// rewrite the row (review of PR #58).
    static func sameText(_ stored: String?, _ incoming: String?) -> Bool {
        switch (stored, incoming) {
        case (nil, nil): true
        case let (stored?, incoming?): stored.utf8.elementsEqual(incoming.utf8)
        default: false
        }
    }

    /// The item's full-text row holds the text `ingest` would index (title, author, body and source title).
    static func storedSearchRow(in db: isolated SQLiteDatabase, rowID: Int64, matches item: FeedItem, sourceTitle: String) throws -> Bool {
        guard let row = try db.query(
            "SELECT title, author, sanitized_body, source_title FROM items_fts WHERE rowid = ?;",
            bindings: [.integer(rowID)]
        ).first else { return false }
        return sameText(row.string("title"), item.title)
            && sameText(row.string("author"), (item.author ?? ""))
            && sameText(row.string("sanitized_body"), item.sanitizedBody)
            && sameText(row.string("source_title"), sourceTitle)
    }

    public func listItems(sourceID: String? = nil, limit: Int = 200, offset: Int = 0) async throws -> [FeedItem] {
        let rows: [SQLiteRow]
        if let sourceID {
            rows = try await database.query(
                """
                SELECT * FROM items
                WHERE source_id = ?
                ORDER BY published_at DESC, ingested_at DESC, id ASC
                LIMIT ? OFFSET ?;
                """,
                bindings: [.text(sourceID), .integer(Int64(limit)), .integer(Int64(offset))]
            )
        } else {
            rows = try await database.query(
                """
                SELECT * FROM items
                ORDER BY published_at DESC, ingested_at DESC, id ASC
                LIMIT ? OFFSET ?;
                """,
                bindings: [.integer(Int64(limit)), .integer(Int64(offset))]
            )
        }
        return try await hydrateAttachments(for: rows.compactMap(mapItem))
    }

    public func items(ids: [String]) async throws -> [FeedItem] {
        guard !ids.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try await database.query(
            "SELECT * FROM items WHERE id IN (\(placeholders));",
            bindings: ids.map { .text($0) }
        )
        let hydrated = try await hydrateAttachments(for: rows.compactMap(mapItem))
        let byID = Dictionary(uniqueKeysWithValues: hydrated.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    public func accessibleItemIDs(_ ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try await database.query(
            "SELECT id FROM items WHERE id IN (\(placeholders));",
            bindings: ids.map { .text($0) }
        )
        return Set(rows.compactMap { $0.string("id") })
    }

    public func item(id: String) async throws -> FeedItem? {
        try await items(ids: [id]).first
    }

    public func deleteItem(id: String) async throws {
        try await database.execute("DELETE FROM items WHERE id = ?;", bindings: [.text(id)])
    }

    public func itemState(itemID: String) async throws -> ItemState {
        let rows = try await database.query(
            "SELECT * FROM item_states WHERE item_id = ? LIMIT 1;",
            bindings: [.text(itemID)]
        )
        guard let row = rows.first else {
            return ItemState(itemID: itemID)
        }
        return mapItemState(row)
    }

    public func itemStates(itemIDs: [String]) async throws -> [String: ItemState] {
        guard !itemIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: itemIDs.count).joined(separator: ",")
        let rows = try await database.query(
            "SELECT * FROM item_states WHERE item_id IN (\(placeholders));",
            bindings: itemIDs.map { .text($0) }
        )
        var result: [String: ItemState] = [:]
        for row in rows {
            let state = mapItemState(row)
            result[state.itemID] = state
        }
        return result
    }

    public func saveItemState(_ state: ItemState) async throws {
        try await database.execute(
            """
            INSERT INTO item_states (item_id, read_at, saved_at, skipped_at, user_override)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(item_id) DO UPDATE SET
                read_at = excluded.read_at,
                saved_at = excluded.saved_at,
                skipped_at = excluded.skipped_at,
                user_override = excluded.user_override;
            """,
            bindings: [
                .text(state.itemID),
                state.readAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                state.savedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                state.skippedAt.map { .double($0.timeIntervalSince1970) } ?? .null,
                .integer(state.userOverride ? 1 : 0),
            ]
        )
    }

    public func countUnreadItems(ingestedAfter date: Date?) async throws -> Int {
        let rows: [SQLiteRow]
        if let date {
            rows = try await database.query(
                """
                SELECT COUNT(*) AS c
                FROM items i
                JOIN sources s ON s.id = i.source_id
                LEFT JOIN item_states st ON st.item_id = i.id
                WHERE s.is_paused = 0
                  AND i.ingested_at > ?
                  AND st.read_at IS NULL
                  AND st.skipped_at IS NULL;
                """,
                bindings: [.double(date.timeIntervalSince1970)]
            )
        } else {
            rows = try await database.query(
                """
                SELECT COUNT(*) AS c
                FROM items i
                JOIN sources s ON s.id = i.source_id
                LEFT JOIN item_states st ON st.item_id = i.id
                WHERE s.is_paused = 0
                  AND st.read_at IS NULL
                  AND st.skipped_at IS NULL;
                """
            )
        }
        return rows.first?.int("c") ?? 0
    }

    public func listEditionCandidates(
        ingestedAtOrBefore cutoff: Date,
        publishedOnOrAfter windowStart: Date?
    ) async throws -> [FeedItem] {
        var sql = """
            SELECT i.*
            FROM items i
            JOIN sources s ON s.id = i.source_id
            LEFT JOIN item_states st ON st.item_id = i.id
            WHERE s.is_paused = 0
              AND i.ingested_at <= ?
              AND st.read_at IS NULL
              AND st.skipped_at IS NULL
            """
        var bindings: [SQLiteValue] = [.double(cutoff.timeIntervalSince1970)]
        if let windowStart {
            sql += " AND i.published_at >= ?"
            bindings.append(.double(windowStart.timeIntervalSince1970))
        }
        sql += " ORDER BY i.published_at DESC, i.ingested_at DESC, i.id ASC;"
        let rows = try await database.query(sql, bindings: bindings)
        return try await hydrateAttachments(for: rows.compactMap(mapItem))
    }

    // MARK: - EditionRepository

    public func activeEdition() async throws -> EditionSnapshot? {
        let rows = try await database.query(
            "SELECT * FROM editions WHERE status = 'active' ORDER BY created_at DESC LIMIT 1;"
        )
        guard let row = rows.first, let edition = mapEdition(row) else { return nil }
        let entryRows = try await database.query(
            "SELECT * FROM edition_entries WHERE edition_id = ? ORDER BY position ASC;",
            bindings: [.text(edition.id)]
        )
        return EditionSnapshot(edition: edition, entries: entryRows.compactMap(mapEditionEntry))
    }

    public func saveEditionSnapshot(_ snapshot: EditionSnapshot) async throws {
        try await database.transaction { db in
            try db.execute(
                """
                INSERT INTO editions (
                    id, title, created_at, cutoff_at, timezone_identifier, status, policy_version, omitted_count
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    status = excluded.status,
                    omitted_count = excluded.omitted_count;
                """,
                bindings: [
                    .text(snapshot.edition.id),
                    .text(snapshot.edition.title),
                    .double(snapshot.edition.createdAt.timeIntervalSince1970),
                    .double(snapshot.edition.cutoffAt.timeIntervalSince1970),
                    .text(snapshot.edition.timezoneIdentifier),
                    .text(snapshot.edition.status.rawValue),
                    .text(snapshot.edition.policyVersion),
                    .integer(Int64(snapshot.edition.omittedCount)),
                ]
            )
            try db.execute(
                "DELETE FROM edition_entries WHERE edition_id = ?;",
                bindings: [.text(snapshot.edition.id)]
            )
            for entry in snapshot.entries {
                try db.execute(
                    """
                    INSERT INTO edition_entries (
                        edition_id, item_id, position, completion_state, is_filtered, filter_explanation,
                        filter_action
                    ) VALUES (?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(entry.editionID),
                        .text(entry.itemID),
                        .integer(Int64(entry.position)),
                        .text(entry.completionState.rawValue),
                        .integer(entry.isFiltered ? 1 : 0),
                        entry.filterExplanation.map { .text($0) } ?? .null,
                        entry.filterAction.map { .text($0.rawValue) } ?? .null,
                    ]
                )
            }
        }
    }

    public func updateEditionEntry(
        editionID: String,
        itemID: String,
        completionState: EditionEntryState,
        isFiltered: Bool? = nil,
        filterExplanation: String? = nil
    ) async throws {
        if let isFiltered {
            try await database.execute(
                """
                UPDATE edition_entries
                SET completion_state = ?, is_filtered = ?, filter_explanation = ?,
                    filter_action = CASE
                        WHEN ? IS NULL THEN NULL
                        WHEN ? = 1 THEN 'moveToFiltered'
                        ELSE filter_action
                    END
                WHERE edition_id = ? AND item_id = ?;
                """,
                // The protocol carries no action: clearing the reason clears the action, moving an
                // entry to Filtered records `moveToFiltered`, and otherwise the stored action stays.
                bindings: [
                    .text(completionState.rawValue),
                    .integer(isFiltered ? 1 : 0),
                    filterExplanation.map { .text($0) } ?? .null,
                    filterExplanation.map { .text($0) } ?? .null,
                    .integer(isFiltered ? 1 : 0),
                    .text(editionID),
                    .text(itemID),
                ]
            )
        } else {
            try await database.execute(
                """
                UPDATE edition_entries
                SET completion_state = ?
                WHERE edition_id = ? AND item_id = ?;
                """,
                bindings: [
                    .text(completionState.rawValue),
                    .text(editionID),
                    .text(itemID),
                ]
            )
        }
    }

    public func setEditionStatus(editionID: String, status: EditionStatus) async throws {
        try await database.execute(
            "UPDATE editions SET status = ? WHERE id = ?;",
            bindings: [.text(status.rawValue), .text(editionID)]
        )
    }

    public func removeEditionEntries(editionID: String, missingItemIDs: [String]) async throws {
        guard !missingItemIDs.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: missingItemIDs.count).joined(separator: ",")
        var bindings: [SQLiteValue] = [.text(editionID)]
        bindings.append(contentsOf: missingItemIDs.map { .text($0) })
        try await database.execute(
            "DELETE FROM edition_entries WHERE edition_id = ? AND item_id IN (\(placeholders));",
            bindings: bindings
        )
    }

    // MARK: - BookmarkRepository

    public func listBookmarks() async throws -> [Bookmark] {
        let rows = try await database.query("SELECT * FROM bookmarks ORDER BY saved_at DESC;")
        return rows.compactMap(mapBookmark)
    }

    public func bookmark(id: String) async throws -> Bookmark? {
        let rows = try await database.query(
            "SELECT * FROM bookmarks WHERE id = ? LIMIT 1;",
            bindings: [.text(id)]
        )
        return rows.first.flatMap(mapBookmark)
    }

    public func upsertBookmark(_ bookmark: Bookmark) async throws {
        let tagsData = (try? JSONEncoder().encode(bookmark.tags)) ?? Data("[]".utf8)
        let tagsJSON = String(decoding: tagsData, as: UTF8.self)
        try await database.execute(
            """
            INSERT INTO bookmarks (
                id, item_id, url, title, source_title, tags_json, notes, saved_at, excerpt
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(url) DO UPDATE SET
                item_id = excluded.item_id,
                title = excluded.title,
                source_title = excluded.source_title,
                tags_json = excluded.tags_json,
                notes = excluded.notes,
                excerpt = excluded.excerpt;
            """,
            bindings: [
                .text(bookmark.id),
                bookmark.itemID.map { .text($0) } ?? .null,
                .text(bookmark.url.absoluteString),
                .text(bookmark.title),
                .text(bookmark.sourceTitle),
                .text(tagsJSON),
                .text(bookmark.notes),
                .double(bookmark.savedAt.timeIntervalSince1970),
                .text(bookmark.excerpt),
            ]
        )
    }

    public func removeBookmark(id: String) async throws {
        try await database.execute("DELETE FROM bookmarks WHERE id = ?;", bindings: [.text(id)])
    }

    // MARK: - FullTextSearchRepository

    public func search(_ query: SearchQuery) async throws -> [SearchResult] {
        let ftsQuery = buildSafeFTSQuery(query.text)
        guard !ftsQuery.isEmpty else { return [] }

        // Two steps (issue #51). First rank every match using only the FTS index and `idx_items_fts_rowid`
        // (bm25, then newest first, then rowid so ties are stable) and keep one page of FTS rowids. Then load just
        // those items, their source titles and snippets. Joining each match through `items_fts.item_id` and sorting
        // whole item rows read most of the library for common terms.
        var rankSQL = """
            SELECT items_fts.rowid AS fts_rowid
            FROM items_fts
            JOIN items i ON i.fts_rowid = items_fts.rowid
            WHERE items_fts MATCH ?
            """
        var bindings: [SQLiteValue] = [.text(ftsQuery)]

        if let sourceID = query.sourceID {
            rankSQL += " AND i.source_id = ?"
            bindings.append(.text(sourceID))
        }
        if let fromDate = query.fromDate {
            rankSQL += " AND i.published_at >= ?"
            bindings.append(.double(fromDate.timeIntervalSince1970))
        }
        if let toDate = query.toDate {
            rankSQL += " AND i.published_at <= ?"
            bindings.append(.double(toDate.timeIntervalSince1970))
        }

        // Ties break on the FTS rowid: deterministic within a search, though an edited item gets a new rowid
        // (a deliberate trade-off that keeps the ranking query covered by the index; review of PR #58).
        rankSQL += " ORDER BY bm25(items_fts), i.published_at DESC, items_fts.rowid ASC LIMIT ? OFFSET ?;"
        bindings.append(.integer(Int64(query.limit)))
        bindings.append(.integer(Int64(query.offset)))

        // Both steps run in one transaction, so an ingest cannot change rowids between ranking and loading the page.
        let rankQuery = rankSQL
        let rankBindings = bindings
        let (page, rows) = try await database.transaction { db -> ([Int64], [SQLiteRow]) in
            let page = try db.query(rankQuery, bindings: rankBindings).compactMap { $0.int64("fts_rowid") }
            guard !page.isEmpty else { return ([], []) }

        // `+rowid` keeps SQLite from turning the IN list into one full-text lookup per rowid (each re-reads the
        // term's whole doclist, ~2 ms for a common prefix): one pass over the matches filters them instead.
            let placeholders = Array(repeating: "?", count: page.count).joined(separator: ",")
            let rows = try db.query(
                """
                SELECT items_fts.rowid AS match_rowid, i.*, s.title AS source_title,
                       snippet(items_fts, 3, '', '', '…', 20) AS snippet_text
                FROM items_fts
                JOIN items i ON i.fts_rowid = items_fts.rowid
                JOIN sources s ON s.id = i.source_id
                WHERE items_fts MATCH ? AND +items_fts.rowid IN (\(placeholders));
                """,
                bindings: [.text(ftsQuery)] + page.map { .integer($0) }
            )
            return (page, rows)
        }
        guard !page.isEmpty else { return [] }
        var byRowID: [Int64: SearchResult] = [:]
        for row in rows {
            guard let rowID = row.int64("match_rowid"), let item = mapItem(row) else { continue }
            let sourceTitle = row.string("source_title") ?? ""
            let snippet = row.string("snippet_text") ?? item.summary
            byRowID[rowID] = SearchResult(item: item, sourceTitle: sourceTitle, snippet: snippet)
        }
        return page.compactMap { byRowID[$0] }
    }

    public func ftsRowCount() async throws -> Int {
        let rows = try await database.query("SELECT COUNT(*) AS c FROM items_fts;")
        return rows.first?.int("c") ?? 0
    }

    // MARK: - AccountRepository

    public func listAccounts() async throws -> [Account] {
        try await database.query("SELECT * FROM accounts ORDER BY provider ASC, handle ASC;").compactMap(mapAccount)
    }

    public func account(id: String) async throws -> Account? {
        try await database.query("SELECT * FROM accounts WHERE id = ? LIMIT 1;", bindings: [.text(id)])
            .first.flatMap(mapAccount)
    }

    public func upsertAccount(_ account: Account) async throws {
        try await database.execute(
            """
            INSERT INTO accounts (id, provider, server_url, remote_id, handle, display_name, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                handle = excluded.handle,
                display_name = excluded.display_name;
            """,
            bindings: [
                .text(account.id),
                .text(account.provider.rawValue),
                .text(account.serverURL.absoluteString),
                .text(account.remoteID),
                .text(account.handle),
                .text(account.displayName),
                .double(account.createdAt.timeIntervalSince1970),
            ]
        )
    }

    public func removeAccount(id: String) async throws {
        try await database.transaction { db in
            // Sources cascade to items, attachments, cursors, item states, edition entries and (via
            // trigger) FTS rows. Bookmarks survive with item_id nulled: they are the user's own data.
            try db.execute("DELETE FROM sources WHERE account_id = ?;", bindings: [.text(id)])
            try db.execute("DELETE FROM accounts WHERE id = ?;", bindings: [.text(id)])
        }
    }

    private func mapAccount(_ row: SQLiteRow) -> Account? {
        guard let id = row.string("id"),
              let provider = row.string("provider").flatMap(SourceProvider.init(rawValue:)),
              let server = row.string("server_url").flatMap(URL.init(string:)),
              let remoteID = row.string("remote_id"),
              let created = row.double("created_at")
        else { return nil }
        return Account(
            id: id,
            provider: provider,
            serverURL: server,
            remoteID: remoteID,
            handle: row.string("handle") ?? "",
            displayName: row.string("display_name") ?? "",
            createdAt: Date(timeIntervalSince1970: created)
        )
    }

    // MARK: - Private helpers

    private func buildSafeFTSQuery(_ raw: String) -> String {
        let tokens = raw
            .split(whereSeparator: { $0.isWhitespace })
            .map { token -> String in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
        return tokens.joined(separator: " AND ")
    }

    private func hydrateAttachments(for items: [FeedItem]) async throws -> [FeedItem] {
        guard !items.isEmpty else { return [] }
        let ids = items.map(\.id)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try await database.query(
            "SELECT * FROM attachments WHERE item_id IN (\(placeholders)) ORDER BY position ASC, rowid ASC;",
            bindings: ids.map { .text($0) }
        )
        var grouped: [String: [Attachment]] = [:]
        for row in rows {
            guard let id = row.string("id"),
                  let itemID = row.string("item_id"),
                  let urlStr = row.string("media_url"),
                  let url = URL(string: urlStr),
                  let kindRaw = row.string("kind"),
                  let kind = AttachmentKind(rawValue: kindRaw)
            else { continue }
            grouped[itemID, default: []].append(
                Attachment(
                    id: id,
                    itemID: itemID,
                    mediaURL: url,
                    kind: kind,
                    altText: row.string("alt_text"),
                    previewURL: row.string("preview_url").flatMap(URL.init(string:)),
                    width: row.int("width"),
                    height: row.int("height"),
                    mimeType: row.string("mime_type"),
                    durationSeconds: row.double("duration_seconds"),
                    loops: row.int("loops") == 1
                )
            )
        }
        return items.map { item in
            FeedItem(
                id: item.id,
                sourceID: item.sourceID,
                externalID: item.externalID,
                canonicalURL: item.canonicalURL,
                author: item.author,
                publishedAt: item.publishedAt,
                publishedAtFallback: item.publishedAtFallback,
                ingestedAt: item.ingestedAt,
                updatedAt: item.updatedAt,
                title: item.title,
                summary: item.summary,
                sanitizedBody: item.sanitizedBody,
                contentHash: item.contentHash,
                hasRemoteMedia: item.hasRemoteMedia,
                isLikelyPartial: item.isLikelyPartial,
                contentWarning: item.contentWarning,
                language: item.language,
                attribution: item.attribution,
                isRepost: item.isRepost,
                isReply: item.isReply,
                attachments: grouped[item.id] ?? []
            )
        }
    }

    private func mapSource(_ row: SQLiteRow) -> Source? {
        guard let id = row.string("id"),
              let feedURLStr = row.string("feed_url"),
              let feedURL = URL(string: feedURLStr),
              let title = row.string("title"),
              let providerRaw = row.string("provider"),
              let provider = SourceProvider(rawValue: providerRaw),
              let healthRaw = row.string("health"),
              let health = SourceHealth(rawValue: healthRaw)
        else { return nil }
        return Source(
            id: id,
            accountID: row.string("account_id"),
            feedURL: feedURL,
            siteURL: row.string("site_url").flatMap(URL.init(string:)),
            title: title,
            groupName: row.string("group_name") ?? "General",
            provider: provider,
            isPaused: row.bool("is_paused"),
            health: health,
            lastFetchedAt: row.double("last_fetched_at").map { Date(timeIntervalSince1970: $0) },
            lastErrorMessage: row.string("last_error_message"),
            capabilities: ConnectorCapabilities(rawValue: row.int("capabilities") ?? ConnectorCapabilities.openFeedDefault.rawValue)
        )
    }

    private func mapItem(_ row: SQLiteRow) -> FeedItem? {
        guard let id = row.string("id"),
              let sourceID = row.string("source_id"),
              let externalID = row.string("external_id"),
              let publishedAt = row.double("published_at"),
              let ingestedAt = row.double("ingested_at"),
              let title = row.string("title"),
              let summary = row.string("summary"),
              let sanitizedBody = row.string("sanitized_body"),
              let contentHash = row.string("content_hash")
        else { return nil }
        return FeedItem(
            id: id,
            sourceID: sourceID,
            externalID: externalID,
            canonicalURL: row.string("canonical_url").flatMap(URL.init(string:)),
            author: row.string("author"),
            publishedAt: Date(timeIntervalSince1970: publishedAt),
            publishedAtFallback: row.bool("published_at_fallback"),
            ingestedAt: Date(timeIntervalSince1970: ingestedAt),
            updatedAt: row.double("updated_at").map { Date(timeIntervalSince1970: $0) },
            title: title,
            summary: summary,
            sanitizedBody: sanitizedBody,
            contentHash: contentHash,
            hasRemoteMedia: row.bool("has_remote_media"),
            isLikelyPartial: row.bool("is_likely_partial"),
            contentWarning: row.string("content_warning"),
            language: row.string("language"),
            attribution: row.string("attribution"),
            isRepost: row.bool("is_repost"),
            isReply: row.bool("is_reply")
        )
    }

    private func mapItemState(_ row: SQLiteRow) -> ItemState {
        ItemState(
            itemID: row.string("item_id") ?? "",
            readAt: row.double("read_at").map { Date(timeIntervalSince1970: $0) },
            savedAt: row.double("saved_at").map { Date(timeIntervalSince1970: $0) },
            skippedAt: row.double("skipped_at").map { Date(timeIntervalSince1970: $0) },
            userOverride: row.bool("user_override")
        )
    }

    private func mapEdition(_ row: SQLiteRow) -> Edition? {
        guard let id = row.string("id"),
              let title = row.string("title"),
              let createdAt = row.double("created_at"),
              let cutoffAt = row.double("cutoff_at"),
              let tz = row.string("timezone_identifier"),
              let statusRaw = row.string("status"),
              let status = EditionStatus(rawValue: statusRaw),
              let policyVersion = row.string("policy_version")
        else { return nil }
        return Edition(
            id: id,
            title: title,
            createdAt: Date(timeIntervalSince1970: createdAt),
            cutoffAt: Date(timeIntervalSince1970: cutoffAt),
            timezoneIdentifier: tz,
            status: status,
            policyVersion: policyVersion,
            omittedCount: row.int("omitted_count") ?? 0
        )
    }

    private func mapEditionEntry(_ row: SQLiteRow) -> EditionEntry? {
        guard let editionID = row.string("edition_id"),
              let itemID = row.string("item_id"),
              let position = row.int("position"),
              let stateRaw = row.string("completion_state"),
              let state = EditionEntryState(rawValue: stateRaw)
        else { return nil }
        return EditionEntry(
            editionID: editionID,
            itemID: itemID,
            position: position,
            completionState: state,
            isFiltered: row.bool("is_filtered"),
            filterExplanation: row.string("filter_explanation"),
            filterAction: row.string("filter_action").flatMap(FilterAction.init(rawValue:))
        )
    }

    private func mapBookmark(_ row: SQLiteRow) -> Bookmark? {
        guard let id = row.string("id"),
              let urlStr = row.string("url"),
              let url = URL(string: urlStr),
              let title = row.string("title"),
              let sourceTitle = row.string("source_title"),
              let savedAt = row.double("saved_at")
        else { return nil }
        let tags: [String]
        if let tagsJSON = row.string("tags_json"),
           let data = tagsJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data)
        {
            tags = decoded
        } else {
            tags = []
        }
        return Bookmark(
            id: id,
            itemID: row.string("item_id"),
            url: url,
            title: title,
            sourceTitle: sourceTitle,
            tags: tags,
            notes: row.string("notes") ?? "",
            savedAt: Date(timeIntervalSince1970: savedAt),
            excerpt: row.string("excerpt") ?? ""
        )
    }
}
