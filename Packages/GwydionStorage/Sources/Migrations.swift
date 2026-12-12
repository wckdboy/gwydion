import Foundation
import GwydionCore

public struct SchemaMigration: Sendable {
    public let version: Int
    public let name: String
    public let sql: String

    public init(version: Int, name: String, sql: String) {
        self.version = version
        self.name = name
        self.sql = sql
    }
}

public enum GwydionMigrations {
    public static let all: [SchemaMigration] = [
        SchemaMigration(
            version: 1,
            name: "initial_phase1_schema",
            sql: """
            CREATE TABLE IF NOT EXISTS sources (
                id TEXT PRIMARY KEY NOT NULL,
                account_id TEXT,
                feed_url TEXT NOT NULL UNIQUE,
                site_url TEXT,
                title TEXT NOT NULL,
                group_name TEXT NOT NULL DEFAULT 'General',
                provider TEXT NOT NULL,
                is_paused INTEGER NOT NULL DEFAULT 0,
                health TEXT NOT NULL DEFAULT 'healthy',
                last_fetched_at REAL,
                last_error_message TEXT,
                capabilities INTEGER NOT NULL DEFAULT 1
            );

            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY NOT NULL,
                source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                external_id TEXT NOT NULL,
                canonical_url TEXT,
                author TEXT,
                published_at REAL NOT NULL,
                published_at_fallback INTEGER NOT NULL DEFAULT 0,
                ingested_at REAL NOT NULL,
                updated_at REAL,
                title TEXT NOT NULL,
                summary TEXT NOT NULL,
                sanitized_body TEXT NOT NULL,
                content_hash TEXT NOT NULL,
                has_remote_media INTEGER NOT NULL DEFAULT 0,
                is_likely_partial INTEGER NOT NULL DEFAULT 0,
                content_warning TEXT,
                language TEXT,
                UNIQUE(source_id, external_id)
            );

            CREATE INDEX IF NOT EXISTS idx_items_chrono
                ON items(published_at DESC, ingested_at DESC, id ASC);
            CREATE INDEX IF NOT EXISTS idx_items_source_published
                ON items(source_id, published_at DESC);

            CREATE TABLE IF NOT EXISTS attachments (
                id TEXT PRIMARY KEY NOT NULL,
                item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                media_url TEXT NOT NULL,
                kind TEXT NOT NULL,
                alt_text TEXT
            );

            CREATE INDEX IF NOT EXISTS idx_attachments_item ON attachments(item_id);

            CREATE TABLE IF NOT EXISTS fetch_cursors (
                source_id TEXT PRIMARY KEY NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                opaque_cursor TEXT,
                etag TEXT,
                last_modified TEXT,
                retry_after REAL
            );

            CREATE TABLE IF NOT EXISTS item_states (
                item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                read_at REAL,
                saved_at REAL,
                skipped_at REAL,
                user_override INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS editions (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                created_at REAL NOT NULL,
                cutoff_at REAL NOT NULL,
                timezone_identifier TEXT NOT NULL,
                status TEXT NOT NULL,
                policy_version TEXT NOT NULL,
                omitted_count INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS edition_entries (
                edition_id TEXT NOT NULL REFERENCES editions(id) ON DELETE CASCADE,
                item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                completion_state TEXT NOT NULL DEFAULT 'unread',
                is_filtered INTEGER NOT NULL DEFAULT 0,
                filter_explanation TEXT,
                PRIMARY KEY (edition_id, item_id)
            );

            CREATE INDEX IF NOT EXISTS idx_edition_entries_order
                ON edition_entries(edition_id, position ASC);

            CREATE TABLE IF NOT EXISTS bookmarks (
                id TEXT PRIMARY KEY NOT NULL,
                item_id TEXT REFERENCES items(id) ON DELETE SET NULL,
                url TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                source_title TEXT NOT NULL,
                tags_json TEXT NOT NULL DEFAULT '[]',
                notes TEXT NOT NULL DEFAULT '',
                saved_at REAL NOT NULL,
                excerpt TEXT NOT NULL DEFAULT ''
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                item_id UNINDEXED,
                title,
                author,
                sanitized_body,
                source_title,
                tokenize='unicode61'
            );

            CREATE TRIGGER IF NOT EXISTS trg_items_delete_fts
            AFTER DELETE ON items
            BEGIN
                DELETE FROM items_fts WHERE item_id = OLD.id;
            END;
            """
        ),
        SchemaMigration(
            version: 2,
            name: "accounts_and_item_attribution",
            sql: """
            CREATE TABLE IF NOT EXISTS accounts (
                id TEXT PRIMARY KEY NOT NULL,
                provider TEXT NOT NULL,
                server_url TEXT NOT NULL,
                remote_id TEXT NOT NULL,
                handle TEXT NOT NULL,
                display_name TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                UNIQUE(provider, server_url, remote_id)
            );

            CREATE INDEX IF NOT EXISTS idx_sources_account ON sources(account_id);

            ALTER TABLE items ADD COLUMN attribution TEXT;
            """
        ),
        SchemaMigration(
            version: 3,
            name: "fts_rowid_addressing",
            // items_fts.item_id is UNINDEXED, so `DELETE … WHERE item_id = ?` scanned the whole index
            // (quadratic ingest; issue #10). Rebuild the index with each item's FTS rowid recorded in
            // items.fts_rowid, and delete by rowid from now on.
            sql: """
            ALTER TABLE items ADD COLUMN fts_rowid INTEGER;

            DROP TRIGGER IF EXISTS trg_items_delete_fts;
            DELETE FROM items_fts;
            INSERT INTO items_fts (rowid, item_id, title, author, sanitized_body, source_title)
                SELECT i.rowid, i.id, i.title, COALESCE(i.author, ''), i.sanitized_body, s.title
                FROM items i JOIN sources s ON s.id = i.source_id;
            UPDATE items SET fts_rowid = rowid;

            CREATE TRIGGER trg_items_delete_fts
            AFTER DELETE ON items
            WHEN OLD.fts_rowid IS NOT NULL
            BEGIN
                DELETE FROM items_fts WHERE rowid = OLD.fts_rowid;
            END;
            """
        ),
        SchemaMigration(
            version: 4,
            name: "attachment_image_metadata",
            // Issue #16: image attachments carry a preview URL and declared dimensions, and keep
            // source order (`position`) so the first image is a stable lead image. Existing rows keep
            // NULL metadata and position 0 (their rowid order is the old insertion order).
            sql: """
            ALTER TABLE attachments ADD COLUMN preview_url TEXT;
            ALTER TABLE attachments ADD COLUMN width INTEGER;
            ALTER TABLE attachments ADD COLUMN height INTEGER;
            ALTER TABLE attachments ADD COLUMN position INTEGER NOT NULL DEFAULT 0;
            """
        ),
        SchemaMigration(
            version: 5,
            name: "item_repost_reply_flags_and_entry_filter_action",
            // Smart filters (issue #17): structured repost/reply signals from the connectors, and the
            // action of the rule behind an entry's filter reason (label vs collapse vs Filtered).
            // Existing rows are backfilled from the connector-written attribution text, the only
            // signal stored before this version; Mastodon replies are picked up on the next refresh.
            sql: """
            ALTER TABLE items ADD COLUMN is_repost INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE items ADD COLUMN is_reply INTEGER NOT NULL DEFAULT 0;
            UPDATE items SET is_repost = 1
                WHERE attribution LIKE 'Boosted by %' OR attribution LIKE 'Reposted by %';
            UPDATE items SET is_reply = 1 WHERE attribution LIKE 'Reply to @%';

            ALTER TABLE edition_entries ADD COLUMN filter_action TEXT;
            UPDATE edition_entries SET filter_action = 'moveToFiltered'
                WHERE is_filtered = 1 AND filter_explanation IS NOT NULL;
            """
        ),
        SchemaMigration(
            version: 6,
            name: "displaced_media",
            // Issue #27: when a refresh replaces an item's attachments, the image URLs that are no longer
            // referenced are remembered per source, so removing the source (or its account) can purge them
            // from the image cache too. Rows cascade with their source. `rowid` orders them so each source keeps
            // only its newest rows (`GwydionStore.displacedMediaLimit`); older images age out of the LRU cache.
            sql: """
            CREATE TABLE displaced_media (
                source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                url TEXT NOT NULL,
                PRIMARY KEY (source_id, url)
            );
            """
        ),
        SchemaMigration(
            version: 7,
            name: "attachment_media_metadata",
            // Issue #44: video and audio attachments keep the MIME type and running time their source declares
            // (the poster reuses `preview_url`). Existing rows keep NULL; the next refresh fills them in.
            sql: """
            ALTER TABLE attachments ADD COLUMN mime_type TEXT;
            ALTER TABLE attachments ADD COLUMN duration_seconds REAL;
            """
        ),
        SchemaMigration(
            version: 8,
            name: "attachment_loops",
            // Issue #44 review: short silent clips presented like animated GIFs (Mastodon `gifv`, Bluesky
            // `presentation: "gif"`) loop muted once tapped. Existing rows default to 0; the next refresh fills them in.
            sql: """
            ALTER TABLE attachments ADD COLUMN loops INTEGER NOT NULL DEFAULT 0;
            """
        ),
        SchemaMigration(
            version: 9,
            name: "ingested_and_fts_rowid_indexes",
            // Issue #51 (measured on a 50k-item library): the new-arrivals count filters on `ingested_at` and scanned
            // every item row on each reload; search joined each full-text match to its item through the FTS content
            // table and sorted whole item rows. `fts_rowid, published_at` lets search rank matches from the index
            // alone and load only the page it returns.
            sql: """
            CREATE INDEX IF NOT EXISTS idx_items_ingested ON items(ingested_at);
            CREATE INDEX IF NOT EXISTS idx_items_fts_rowid ON items(fts_rowid, published_at);
            """
        ),
    ]

    public static func apply(to database: SQLiteDatabase, migrations: [SchemaMigration] = all) async throws {
        try await database.execute("""
            CREATE TABLE IF NOT EXISTS schema_migrations (
                version INTEGER PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                applied_at REAL NOT NULL
            );
            """)

        let existingRows = try await database.query("SELECT version FROM schema_migrations;")
        let appliedVersions = Set(existingRows.compactMap { $0.int("version") })

        for migration in migrations.sorted(by: { $0.version < $1.version }) {
            guard !appliedVersions.contains(migration.version) else { continue }
            try await database.transaction { db in
                try db.executeScript(migration.sql)
                try db.execute(
                    "INSERT INTO schema_migrations (version, name, applied_at) VALUES (?, ?, ?);",
                    bindings: [
                        .integer(Int64(migration.version)),
                        .text(migration.name),
                        .double(Date().timeIntervalSince1970),
                    ]
                )
            }
        }
    }

    public static func currentVersion(of database: SQLiteDatabase) async throws -> Int {
        let rows = try await database.query("SELECT COALESCE(MAX(version), 0) AS v FROM schema_migrations;")
        return rows.first?.int("v") ?? 0
    }
}
