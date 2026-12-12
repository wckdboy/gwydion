import Foundation
import Testing
@testable import GwydionConnectors
import GwydionCore
import GwydionNetworking

// Synthetic fixtures shaped after docs.joinmastodon.org entity examples. No real accounts.

private let server = URL(string: "https://social.example")!

private func json(_ string: String, status: Int = 200, url: URL = server) -> HTTPResponse {
    HTTPResponse(statusCode: status, headers: ["Content-Type": "application/json"], body: Data(string.utf8), finalURL: url)
}

private func statusJSON(
    id: String,
    createdAt: String = "2026-12-10T09:00:00.000Z",
    content: String = "<p>Hello <a href='https://social.example/tags/swift'>#swift</a></p>",
    spoiler: String = "",
    sensitive: Bool = false,
    visibility: String = "public",
    reblog: String = "null",
    filtered: String = "[]",
    account: String = #"{"id":"1","username":"alice","acct":"alice","display_name":"Alice","url":"https://social.example/@alice"}"#
) -> String {
    """
    {"id":"\(id)","uri":"https://social.example/users/alice/statuses/\(id)","url":"https://social.example/@alice/\(id)",
     "created_at":"\(createdAt)","account":\(account),"content":"\(content)","spoiler_text":"\(spoiler)",
     "sensitive":\(sensitive),"visibility":"\(visibility)","language":"en","reblog":\(reblog),
     "media_attachments":[{"id":"m1","type":"image","url":"https://files.social.example/m1.png","preview_url":null,"description":"A diagram"}],
     "filtered":\(filtered)}
    """
}

private let credential = MastodonCredential(
    serverURL: server,
    registration: MastodonAppRegistration(clientID: "cid", clientSecret: "csecret"),
    accessToken: "token-123"
)

private func credentialStore(accountID: String = "acct1") throws -> InMemoryCredentialStore {
    let store = InMemoryCredentialStore()
    try store.save(try JSONEncoder().encode(credential), for: MastodonCredential.key(accountID: accountID))
    return store
}

private let source = Source(
    id: "src_m",
    accountID: "acct1",
    feedURL: URL(string: "https://social.example/@alice")!,
    title: "@alice@social.example",
    provider: .mastodon
)

@Suite("Mastodon server input")
struct MastodonServerInputTests {
    @Test(arguments: [
        ("social.example", "https://social.example"),
        ("https://Social.Example/", "https://social.example"),
        ("alice@social.example", "https://social.example"),
        ("@alice@social.example", "https://social.example"),
        ("  social.example  ", "https://social.example"),
    ])
    func normalizes(input: String, expected: String) throws {
        #expect(try MastodonClient.serverURL(from: input).absoluteString == expected)
    }

    @Test(arguments: ["", "localhost", "192.168.1.10", "@bob@127.0.0.1", "http://[::1]"])
    func rejectsEmptyOrPrivate(input: String) {
        #expect(throws: GwydionError.self) { try MastodonClient.serverURL(from: input) }
    }

    @Test func idOrderingIsLengthThenLexical() {
        #expect(MastodonClient.isNewer("110", than: "99"))
        #expect(MastodonClient.isNewer("1000000000000000001", than: "999999999999999999"))
        #expect(!MastodonClient.isNewer("100", than: "101"))
    }
}

@Suite("Mastodon OAuth")
struct MastodonOAuthTests {
    @Test func registrationRequestsLeastPrivilegeScopesAndCustomRedirect() async throws {
        let http = StubHTTPClient { _ in json(#"{"id":"9","name":"Gwydion","client_id":"cid","client_secret":"csecret","redirect_uris":["app.gwydion://oauth/mastodon"]}"#) }
        let registration = try await MastodonClient(http: http).registerApp(server: server)
        #expect(registration == MastodonAppRegistration(clientID: "cid", clientSecret: "csecret"))
        let request = try #require(http.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.absoluteString == "https://social.example/api/v1/apps")
        let body = try #require(request.body.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["scopes"] as? String == "read:statuses read:accounts")
        #expect(body["redirect_uris"] as? [String] == ["app.gwydion://oauth/mastodon"])
    }

    @Test func authorizationURLCarriesPKCEStateAndForceLogin() throws {
        let pkce = PKCEPair(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        // RFC 7636 Appendix B test vector.
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let url = MastodonClient(http: StubHTTPClient { _ in json("{}") })
            .authorizationURL(server: server, registration: credential.registration, state: "st", pkce: pkce)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(url.path == "/oauth/authorize")
        #expect(query["code_challenge"] == pkce.challenge)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["state"] == "st")
        #expect(query["force_login"] == "true")
        #expect(query["redirect_uri"] == "app.gwydion://oauth/mastodon")
    }

    @Test func tokenExchangeSendsVerifierAsForm() async throws {
        let http = StubHTTPClient { _ in json(#"{"access_token":"tok","token_type":"Bearer","scope":"read:statuses read:accounts","created_at":1}"#) }
        let token = try await MastodonClient(http: http).exchangeCode(
            server: server, registration: credential.registration, code: "c0de", pkce: PKCEPair(verifier: "v")
        )
        #expect(token == "tok")
        let body = String(decoding: try #require(http.requests.first?.body), as: UTF8.self)
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code_verifier=v"))
        #expect(body.contains("redirect_uri=app.gwydion%3A%2F%2Foauth%2Fmastodon"))
    }

    @Test func callbackValidation() throws {
        let ok = URL(string: "app.gwydion://oauth/mastodon?code=abc&state=s1")!
        #expect(try OAuthSupport.authorizationCode(from: ok, expectedState: "s1", expectedPath: "/oauth/mastodon") == "abc")
        let wrongState = URL(string: "app.gwydion://oauth/mastodon?code=abc&state=evil")!
        #expect(throws: GwydionError.self) {
            try OAuthSupport.authorizationCode(from: wrongState, expectedState: "s1", expectedPath: "/oauth/mastodon")
        }
        let denied = URL(string: "app.gwydion://oauth/mastodon?error=access_denied&state=s1")!
        #expect(throws: GwydionError.unauthorized) {
            try OAuthSupport.authorizationCode(from: denied, expectedState: "s1", expectedPath: "/oauth/mastodon")
        }
        let otherScheme = URL(string: "evil://oauth/mastodon?code=abc&state=s1")!
        #expect(throws: GwydionError.self) {
            try OAuthSupport.authorizationCode(from: otherScheme, expectedState: "s1", expectedPath: "/oauth/mastodon")
        }
    }

    @Test func randomTokensAreURLSafeAndUnique() {
        let a = OAuthSupport.randomToken(), b = OAuthSupport.randomToken()
        #expect(a != b)
        #expect(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }
}

@Suite("Mastodon status mapping")
struct MastodonMapperTests {
    private func decode(_ string: String) throws -> MastodonStatus {
        try MastodonClient.decoder().decode(MastodonStatus.self, from: Data(string.utf8))
    }

    @Test func mapsPostAsTitlelessItemWithProvenance() throws {
        let item = try #require(MastodonMapper.item(from: try decode(statusJSON(id: "101")), sourceID: "s", ingestedAt: .now))
        #expect(item.title.isEmpty)
        #expect(item.sanitizedBody == "Hello #swift")
        #expect(item.author == "Alice (@alice)")
        #expect(item.canonicalURL?.absoluteString == "https://social.example/@alice/101")
        #expect(item.externalID == "101")
        #expect(!item.isLikelyPartial)
        #expect(item.attachments.first?.altText == "A diagram")
        #expect(item.hasRemoteMedia)
        #expect(item.publishedAt == ISO8601DateFormatter().date(from: "2026-12-10T09:00:00Z"))
    }

    @Test func boostKeepsOriginalAuthorAndRecordsBooster() throws {
        let inner = statusJSON(id: "50", account: #"{"id":"2","username":"bob","acct":"bob@other.example","display_name":"","url":null}"#)
        let outer = statusJSON(id: "102", reblog: inner)
        let item = try #require(MastodonMapper.item(from: try decode(outer), sourceID: "s", ingestedAt: .now))
        #expect(item.author == "@bob@other.example")
        #expect(item.attribution == "Boosted by Alice (@alice)")
        #expect(item.externalID == "102")
    }

    @Test func repliesAndBoostsSetStructuredFlags() throws {
        // `in_reply_to_id` per docs.joinmastodon.org/entities/Status; absent and null both mean "not a reply".
        let plain = try #require(MastodonMapper.item(from: try decode(statusJSON(id: "201")), sourceID: "s", ingestedAt: .now))
        #expect(!plain.isReply && !plain.isRepost)

        let replyJSON = statusJSON(id: "202").replacingOccurrences(of: #""reblog":null"#, with: #""reblog":null,"in_reply_to_id":"200","in_reply_to_account_id":"7""#)
        let reply = try #require(MastodonMapper.item(from: try decode(replyJSON), sourceID: "s", ingestedAt: .now))
        #expect(reply.isReply && !reply.isRepost)

        let explicitNull = statusJSON(id: "203").replacingOccurrences(of: #""reblog":null"#, with: #""reblog":null,"in_reply_to_id":null"#)
        #expect(try #require(MastodonMapper.item(from: try decode(explicitNull), sourceID: "s", ingestedAt: .now)).isReply == false)

        // A boost of a reply: the item is a repost, and the boosted original is a reply.
        let boost = try #require(MastodonMapper.item(from: try decode(statusJSON(id: "204", reblog: replyJSON)), sourceID: "s", ingestedAt: .now))
        #expect(boost.isRepost && boost.isReply)
    }

    @Test func contentWarningsAndFilters() throws {
        let cw = try #require(MastodonMapper.item(from: try decode(statusJSON(id: "1", spoiler: "Spoilers")), sourceID: "s", ingestedAt: .now))
        #expect(cw.contentWarning == "Spoilers")
        let sensitive = try #require(MastodonMapper.item(from: try decode(statusJSON(id: "2", sensitive: true)), sourceID: "s", ingestedAt: .now))
        #expect(sensitive.contentWarning == "Marked sensitive by the author")
        let warn = #"[{"filter":{"title":"Elections","filter_action":"warn"},"keyword_matches":["vote"]}]"#
        let warned = try #require(MastodonMapper.item(from: try decode(statusJSON(id: "3", filtered: warn)), sourceID: "s", ingestedAt: .now))
        #expect(warned.contentWarning == "Filtered by your server: Elections")
        let hide = #"[{"filter":{"title":"Spam","filter_action":"hide"}}]"#
        #expect(MastodonMapper.item(from: try decode(statusJSON(id: "4", filtered: hide)), sourceID: "s", ingestedAt: .now) == nil)
    }

    @Test func directMessagesAreNeverIngested() throws {
        #expect(MastodonMapper.item(from: try decode(statusJSON(id: "5", visibility: "direct")), sourceID: "s", ingestedAt: .now) == nil)
    }

    @Test func scriptAndUnsafeLinksAreNeutralized() throws {
        let hostile = statusJSON(id: "6", content: "<p>x<script>alert(1)</script></p>")
        let item = try #require(MastodonMapper.item(from: try decode(hostile), sourceID: "s", ingestedAt: .now))
        #expect(!item.sanitizedBody.contains("alert"))
    }
}

@Suite("Mastodon timeline connector")
struct MastodonConnectorTests {
    @Test func firstFetchReadsNewestPageAndStoresNewestIDAsCursor() async throws {
        let http = StubHTTPClient { _ in json("[\(statusJSON(id: "120")),\(statusJSON(id: "119"))]") }
        let connector = MastodonTimelineConnector(client: MastodonClient(http: http), credentials: try credentialStore())
        let page = try await connector.fetch(FetchRequest(source: source))
        #expect(page.items.map(\.externalID) == ["120", "119"])
        #expect(page.nextCursor?.opaqueCursor == "120")
        let request = try #require(http.requests.first)
        #expect(request.headers["Authorization"] == "Bearer token-123")
        #expect(!(request.url.query ?? "").contains("min_id"))
    }

    @Test func laterFetchPagesForwardFromCursorAndStopsWhenCaughtUp() async throws {
        let http = StubHTTPClient { request in
            let query = request.url.query ?? ""
            if query.contains("min_id=120") {
                let page = (121...160).reversed().map { statusJSON(id: String($0)) }.joined(separator: ",")
                return json("[\(page)]")
            }
            if query.contains("min_id=160") { return json("[\(statusJSON(id: "161"))]") }
            return json("[]")
        }
        let connector = MastodonTimelineConnector(client: MastodonClient(http: http), credentials: try credentialStore())
        let page = try await connector.fetch(
            FetchRequest(source: source, cursor: FetchCursor(sourceID: source.id, opaqueCursor: "120"))
        )
        #expect(page.items.count == 41)
        #expect(page.nextCursor?.opaqueCursor == "161")
        #expect(http.requests.count == 2)
    }

    @Test func pagingIsBoundedByPageSize() async throws {
        let counter = Counter()
        let http = StubHTTPClient { _ in
            let base = 1000 + counter.next() * 40
            let page = (base..<(base + 40)).reversed().map { statusJSON(id: String($0)) }.joined(separator: ",")
            return json("[\(page)]")
        }
        let connector = MastodonTimelineConnector(client: MastodonClient(http: http), credentials: try credentialStore())
        let page = try await connector.fetch(
            FetchRequest(source: source, cursor: FetchCursor(sourceID: source.id, opaqueCursor: "999"), pageSize: 80)
        )
        #expect(page.items.count == 80)
        #expect(http.requests.count == 2)
    }

    @Test func missingCredentialIsUnauthorized() async throws {
        let connector = MastodonTimelineConnector(
            client: MastodonClient(http: StubHTTPClient { _ in json("[]") }),
            credentials: InMemoryCredentialStore()
        )
        await #expect(throws: GwydionError.unauthorized) { try await connector.fetch(FetchRequest(source: source)) }
    }

    @Test func regeneratingHomeFeedIsTransient() async throws {
        let http = StubHTTPClient { _ in json("[]", status: 206) }
        let connector = MastodonTimelineConnector(client: MastodonClient(http: http), credentials: try credentialStore())
        await #expect(throws: GwydionError.self) { try await connector.fetch(FetchRequest(source: source)) }
    }

    @Test func capabilitiesAreReadOnly() {
        let connector = MastodonTimelineConnector(client: MastodonClient(http: StubHTTPClient { _ in json("[]") }), credentials: InMemoryCredentialStore())
        #expect(!connector.capabilities.contains(.write))
        #expect(connector.capabilities.contains(.readTimeline))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        defer { value += 1 }
        return value
    }
}
