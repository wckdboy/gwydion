import Foundation
import Synchronization
import Testing
import GwydionConnectors
import GwydionCore
import GwydionNetworking
import GwydionStorage

/// Fake Mastodon server for the full sign-in → refresh → removal lifecycle. Synthetic data only.
private final class FakeMastodon: HTTPClient, Sendable {
    let revoked = Mutex(false)

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.url.path
        let body: String
        switch path {
        case "/api/v1/apps":
            body = #"{"client_id":"cid","client_secret":"csecret"}"#
        case "/oauth/token":
            body = #"{"access_token":"tok","token_type":"Bearer"}"#
        case "/api/v1/accounts/verify_credentials":
            guard request.headers["Authorization"] == "Bearer tok" else {
                return HTTPResponse(statusCode: 401, headers: [:], body: Data(), finalURL: request.url)
            }
            body = #"{"id":"77","username":"alice","acct":"alice","display_name":"Alice","url":"https://social.example/@alice"}"#
        case "/api/v1/timelines/home":
            body = """
            [{"id":"500","uri":"https://social.example/s/500","url":"https://social.example/@alice/500",
              "created_at":"2026-12-10T09:00:00Z","account":{"id":"77","username":"alice","acct":"alice","display_name":"Alice","url":null},
              "content":"<p>Local-first reading</p>","spoiler_text":"","sensitive":false,"visibility":"public",
              "language":"en","reblog":null,"media_attachments":[]}]
            """
        case "/oauth/revoke":
            revoked.withLock { $0 = true }
            body = "{}"
        default:
            return HTTPResponse(statusCode: 404, headers: [:], body: Data(), finalURL: request.url)
        }
        let response = HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8), finalURL: request.url)
        return try HTTPStatusMapper.validate(response)
    }
}

@Suite("Account lifecycle")
struct AccountServiceTests {
    @Test func signInRefreshAndRemovalPurgesEverything() async throws {
        let store = try await GwydionStore.openInMemory()
        let credentials = InMemoryCredentialStore()
        let http = FakeMastodon()
        let client = MastodonClient(http: http)
        let service = AccountService(accounts: store, sources: store, credentials: credentials, mastodon: client)

        let pending = try await service.beginMastodonLogin(serverInput: "@alice@social.example")
        #expect(pending.authorizationURL.host == "social.example")
        let callback = URL(string: "app.gwydion://oauth/mastodon?code=abc&state=\(pending.state)")!
        let account = try await service.completeMastodonLogin(pending, callbackURL: callback)
        #expect(account.handle == "alice@social.example")
        #expect(credentials.keys == [MastodonCredential.key(accountID: account.id)])

        let sources = try await store.listSources()
        let source = try #require(sources.first)
        #expect(source.provider == .mastodon && source.accountID == account.id)

        // Credentials must never reach SQLite.
        let rows = try await store.database.query("SELECT * FROM accounts;")
        #expect(rows.count == 1)
        let accountRow = "\(rows)"
        #expect(!accountRow.contains("tok") && !accountRow.contains("csecret"))

        let coordinator = FeedRefreshCoordinator(
            sources: store,
            items: store,
            connectorFor: { _ in MastodonTimelineConnector(client: client, credentials: credentials) }
        )
        let report = await coordinator.refreshAll()
        #expect(report.insertedCount == 1)
        #expect(try await store.search(SearchQuery(text: "reading")).count == 1)

        // Sign-in again replaces the token without duplicating the account or source.
        let again = try await service.beginMastodonLogin(serverInput: "social.example")
        try await service.completeMastodonLogin(
            again, callbackURL: URL(string: "app.gwydion://oauth/mastodon?code=x&state=\(again.state)")!
        )
        #expect(try await store.listAccounts().count == 1)
        #expect(try await store.listSources().count == 1)

        try await service.removeAccount(id: account.id)
        #expect(http.revoked.withLock { $0 })
        #expect(credentials.keys.isEmpty)
        #expect(try await store.listAccounts().isEmpty)
        #expect(try await store.listSources().isEmpty)
        #expect(try await store.listItems(sourceID: nil, limit: 10, offset: 0).isEmpty)
        #expect(try await store.ftsRowCount() == 0)
        #expect(try await store.cursor(forSourceID: source.id) == nil)
    }

    @Test func mismatchedStateStoresNothing() async throws {
        let store = try await GwydionStore.openInMemory()
        let credentials = InMemoryCredentialStore()
        let service = AccountService(
            accounts: store, sources: store, credentials: credentials, mastodon: MastodonClient(http: FakeMastodon())
        )
        let pending = try await service.beginMastodonLogin(serverInput: "social.example")
        await #expect(throws: GwydionError.self) {
            try await service.completeMastodonLogin(
                pending, callbackURL: URL(string: "app.gwydion://oauth/mastodon?code=abc&state=forged")!
            )
        }
        #expect(credentials.keys.isEmpty)
        #expect(try await store.listAccounts().isEmpty)
    }
}

@Suite("Schema upgrades")
struct SchemaUpgradeTests {
    @Test func upgradesAVersionOneDatabaseInPlace() async throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try await GwydionMigrations.apply(to: db, migrations: Array(GwydionMigrations.all.prefix(1)))
        try await db.execute(
            "INSERT INTO sources (id, feed_url, title, provider) VALUES ('s1', 'https://a.example/feed', 'A', 'rss');"
        )
        try await db.execute(
            """
            INSERT INTO items (id, source_id, external_id, published_at, ingested_at, title, summary, sanitized_body, content_hash)
            VALUES ('i1', 's1', 'e1', 1, 1, 'Lattice harbor', 'S', 'B', 'h');
            """
        )
        // v1 wrote FTS rows keyed only by item_id.
        try await db.execute(
            "INSERT INTO items_fts (item_id, title, author, sanitized_body, source_title) VALUES ('i1', 'Lattice harbor', '', 'B', 'A');"
        )
        #expect(try await GwydionMigrations.currentVersion(of: db) == 1)
        try await GwydionMigrations.apply(to: db)
        #expect(try await GwydionMigrations.currentVersion(of: db) == GwydionMigrations.all.map(\.version).max())
        let store = GwydionStore(database: db)
        let item = try #require(try await store.item(id: "i1"))
        #expect(item.attribution == nil)
        #expect(try await store.listAccounts().isEmpty)

        // v3 rebuilt the index with rowid addressing: search works, no duplicate rows, and
        // re-ingesting and deleting keep the index in step with the items table.
        #expect(try await store.ftsRowCount() == 1)
        #expect(try await store.search(SearchQuery(text: "lattice")).map(\.item.id) == ["i1"])
        let updated = FeedItem(
            id: "i1", sourceID: "s1", externalID: "e1", publishedAt: Date(timeIntervalSince1970: 1),
            ingestedAt: Date(timeIntervalSince1970: 1), title: "Meridian quartz", summary: "S",
            sanitizedBody: "B", contentHash: "h2"
        )
        _ = try await store.ingest(items: [updated], cursor: nil, sourceID: "s1", fetchedAt: Date())
        #expect(try await store.ftsRowCount() == 1)
        #expect(try await store.search(SearchQuery(text: "lattice")).isEmpty)
        #expect(try await store.search(SearchQuery(text: "meridian")).count == 1)
        try await store.deleteItem(id: "i1")
        #expect(try await store.ftsRowCount() == 0)
    }
}
