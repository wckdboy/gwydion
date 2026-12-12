import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import GwydionConnectors
import GwydionCore
import GwydionNetworking

// Synthetic AT Protocol fixtures. No real accounts, servers or tokens.

private let did = "did:plc:testalice123"
private let pds = URL(string: "https://pds.example")!
private let issuer = "https://auth.example"

private func response(_ status: Int, _ body: String, headers: [String: String] = [:], url: URL) -> HTTPResponse {
    HTTPResponse(statusCode: status, headers: headers, body: Data(body.utf8), finalURL: url)
}

private func decodeSegment(_ segment: Substring) throws -> [String: Any] {
    var base64 = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 { base64 += "=" }
    let data = try #require(Data(base64Encoded: base64))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("DPoP")
struct DPoPTests {
    @Test func proofIsAValidES256JWSBoundToMethodURLNonceAndToken() throws {
        let (signer, _) = DPoPSigner.generate()
        let url = URL(string: "https://pds.example/xrpc/app.bsky.feed.getTimeline?limit=50#frag")!
        let jwt = try signer.proof(method: "get", url: url, nonce: "n-1", accessToken: "tok")
        let parts = jwt.split(separator: ".")
        #expect(parts.count == 3)
        let header = try decodeSegment(parts[0]), payload = try decodeSegment(parts[1])
        #expect(header["typ"] as? String == "dpop+jwt" && header["alg"] as? String == "ES256")
        #expect(payload["htm"] as? String == "GET")
        #expect(payload["htu"] as? String == "https://pds.example/xrpc/app.bsky.feed.getTimeline")
        #expect(payload["nonce"] as? String == "n-1")
        #expect(payload["ath"] as? String == OAuthSupport.base64URL(Data(SHA256.hash(data: Data("tok".utf8)))))
        #expect((payload["jti"] as? String)?.isEmpty == false)

        // Verify the signature with the public key carried in the JWK header.
        let jwk = try #require(header["jwk"] as? [String: String])
        func raw(_ s: String) throws -> Data {
            var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b.count % 4 != 0 { b += "=" }
            return try #require(Data(base64Encoded: b))
        }
        let publicKey = try P256.Signing.PublicKey(rawRepresentation: try raw(jwk["x"]!) + raw(jwk["y"]!))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: try raw(String(parts[2])))
        #expect(publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
        #expect(jwk["d"] == nil, "private key material must never appear in the proof")
    }

    @Test func eachProofHasAUniqueJTI() throws {
        let (signer, _) = DPoPSigner.generate()
        let url = URL(string: "https://pds.example/x")!
        let a = try decodeSegment(try signer.proof(method: "GET", url: url, nonce: nil, accessToken: nil).split(separator: ".")[1])
        let b = try decodeSegment(try signer.proof(method: "GET", url: url, nonce: nil, accessToken: nil).split(separator: ".")[1])
        #expect(a["jti"] as? String != b["jti"] as? String)
        #expect(a["nonce"] == nil && a["ath"] == nil)
    }
}

@Suite("AT Protocol identity")
struct AtprotoIdentityTests {
    @Test(arguments: [("@Alice.BSKY.social", "alice.bsky.social"), ("at://alice.example.com", "alice.example.com")])
    func normalizesHandles(input: String, expected: String) throws {
        #expect(try AtprotoIdentityResolver.normalizeHandle(input) == expected)
    }

    @Test(arguments: ["", "alice", "alice..example", "-a.example", "alice.123", "al ice.example"])
    func rejectsInvalidHandles(input: String) {
        #expect(throws: GwydionError.self) { try AtprotoIdentityResolver.normalizeHandle(input) }
    }

    private func identityServer(alsoKnownAs: String) -> StubHTTPClient {
        StubHTTPClient { request in
            switch request.url.absoluteString {
            case "https://alice.example.com/.well-known/atproto-did":
                return response(200, did, url: request.url)
            case "https://plc.directory/\(did)":
                return response(200, """
                {"id":"\(did)","alsoKnownAs":["\(alsoKnownAs)"],
                 "service":[{"id":"#atproto_pds","type":"AtprotoPersonalDataServer","serviceEndpoint":"https://pds.example"}]}
                """, url: request.url)
            default:
                return response(404, "", url: request.url)
            }
        }
    }

    @Test func resolvesHandleViaWellKnownAndVerifiesBothDirections() async throws {
        let identity = try await AtprotoIdentityResolver(http: identityServer(alsoKnownAs: "at://alice.example.com"))
            .resolve(handleInput: "alice.example.com")
        #expect(identity == AtprotoIdentity(did: did, handle: "alice.example.com", pdsURL: pds))
    }

    @Test func rejectsHandleNotClaimedByDIDDocument() async {
        let resolver = AtprotoIdentityResolver(http: identityServer(alsoKnownAs: "at://mallory.example.com"))
        await #expect(throws: GwydionError.self) { try await resolver.resolve(handleInput: "alice.example.com") }
    }
}

/// Fake PDS + authorization server: demands a DPoP nonce on first contact, like real servers.
private final class FakeAtproto: HTTPClient, Sendable {
    let requests = Mutex<[HTTPRequest]>([])
    let tokenSub: String
    let timelinePages: [String]

    init(tokenSub: String = did, timelinePages: [String] = []) {
        self.tokenSub = tokenSub
        self.timelinePages = timelinePages
    }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        let url = request.url
        let path = url.path
        let hasNonce = request.headers["DPoP"].map { proof in
            (try? decodeSegment(proof.split(separator: ".")[1]))?["nonce"] as? String == "server-nonce"
        } ?? false
        switch (url.host ?? "", path) {
        case ("alice.example.com", "/.well-known/atproto-did"):
            return response(200, did, url: url)
        case ("plc.directory", _):
            return response(200, """
            {"id":"\(did)","alsoKnownAs":["at://alice.example.com"],
             "service":[{"id":"#atproto_pds","type":"AtprotoPersonalDataServer","serviceEndpoint":"https://pds.example"}]}
            """, url: url)
        case ("pds.example", "/.well-known/oauth-protected-resource"):
            return response(200, #"{"resource":"https://pds.example","authorization_servers":["https://auth.example"]}"#, url: url)
        case ("auth.example", "/.well-known/oauth-authorization-server"):
            return response(200, """
            {"issuer":"https://auth.example","authorization_endpoint":"https://auth.example/oauth/authorize",
             "token_endpoint":"https://auth.example/oauth/token","pushed_authorization_request_endpoint":"https://auth.example/oauth/par",
             "revocation_endpoint":"https://auth.example/oauth/revoke","dpop_signing_alg_values_supported":["ES256"]}
            """, url: url)
        case ("auth.example", "/oauth/par"), ("auth.example", "/oauth/token"):
            guard hasNonce else {
                return response(400, #"{"error":"use_dpop_nonce"}"#, headers: ["DPoP-Nonce": "server-nonce"], url: url)
            }
            if path == "/oauth/par" { return response(201, #"{"request_uri":"urn:ietf:params:oauth:request_uri:abc","expires_in":60}"#, url: url) }
            return response(200, """
            {"access_token":"at-1","token_type":"DPoP","expires_in":300,"refresh_token":"rt-1","scope":"atproto rpc:app.bsky.feed.getTimeline?aud=*","sub":"\(tokenSub)"}
            """, url: url)
        case ("pds.example", "/xrpc/app.bsky.feed.getTimeline"):
            guard hasNonce else {
                return response(401, "", headers: ["DPoP-Nonce": "server-nonce", "WWW-Authenticate": #"DPoP error="use_dpop_nonce""#], url: url)
            }
            let query = url.query ?? ""
            let body = query.contains("cursor=c2") ? timelinePages.last! : timelinePages.first!
            return response(200, body, url: url)
        default:
            return response(404, "", url: url)
        }
    }

    var paths: [String] { requests.withLock { $0.map { "\($0.url.host ?? "")\($0.url.path)" } } }
}

private func post(_ id: String, text: String, labels: String = "[]") -> String {
    """
    {"uri":"at://\(did)/app.bsky.feed.post/\(id)","cid":"c","author":{"did":"\(did)","handle":"alice.example.com","displayName":"Alice"},
     "record":{"$type":"app.bsky.feed.post","text":"\(text)","createdAt":"2026-12-10T08:00:00.000Z","langs":["en"]},
     "indexedAt":"2026-12-10T08:00:01.000Z","labels":\(labels)}
    """
}

@Suite("Bluesky OAuth")
struct BlueskyOAuthTests {
    @Test func signInUsesPARPKCEAndDPoPNonceRetryThenVerifiesSubject() async throws {
        let http = FakeAtproto()
        let auth = BlueskyAuth(http: http)
        let pending = try await auth.begin(handleInput: "@alice.example.com")
        #expect(pending.authorizationURL.absoluteString.hasPrefix("https://auth.example/oauth/authorize?"))
        #expect(pending.authorizationURL.query?.contains("request_uri=urn") == true)
        #expect(pending.authorizationURL.query?.contains("code_challenge") == false, "PKCE goes in the PAR body, not the URL")

        let par = try #require(http.requests.withLock { $0.last { $0.url.path == "/oauth/par" } })
        let form = String(decoding: try #require(par.body), as: UTF8.self)
        #expect(form.contains("code_challenge_method=S256"))
        #expect(form.contains("client_id=https%3A%2F%2Fgwydion.app%2Foauth%2Fclient-metadata.json"))
        #expect(form.contains("redirect_uri=app.gwydion%3A%2Foauth%2Fbluesky"))
        #expect(http.paths.filter { $0 == "auth.example/oauth/par" }.count == 2, "one nonce challenge, one retry")

        let callback = URL(string: "app.gwydion:/oauth/bluesky?code=xyz&state=\(pending.state)&iss=https%3A%2F%2Fauth.example")!
        let credential = try await auth.complete(pending, callbackURL: callback)
        #expect(credential.did == did && credential.accessToken == "at-1" && credential.refreshToken == "rt-1")
        #expect(credential.pdsURL == pds && credential.issuer == issuer)
    }

    @Test func rejectsTokenForAnotherAccount() async throws {
        let auth = BlueskyAuth(http: FakeAtproto(tokenSub: "did:plc:mallory"))
        let pending = try await auth.begin(handleInput: "alice.example.com")
        let callback = URL(string: "app.gwydion:/oauth/bluesky?code=xyz&state=\(pending.state)")!
        await #expect(throws: GwydionError.self) { try await auth.complete(pending, callbackURL: callback) }
    }

    @Test func rejectsCallbackFromAnotherIssuer() async throws {
        let auth = BlueskyAuth(http: FakeAtproto())
        let pending = try await auth.begin(handleInput: "alice.example.com")
        let callback = URL(string: "app.gwydion:/oauth/bluesky?code=xyz&state=\(pending.state)&iss=https%3A%2F%2Fevil.example")!
        await #expect(throws: GwydionError.self) { try await auth.complete(pending, callbackURL: callback) }
    }

    @Test func clientMetadataOnTheSiteMatchesTheApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("site/oauth/client-metadata.json"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["client_id"] as? String == BlueskyOAuthClient.clientID)
        #expect(json["redirect_uris"] as? [String] == [BlueskyOAuthClient.redirectURI])
        #expect(json["scope"] as? String == BlueskyOAuthClient.scope)
        #expect(json["application_type"] as? String == "native")
        #expect(json["token_endpoint_auth_method"] as? String == "none")
        #expect(json["dpop_bound_access_tokens"] as? Bool == true)
        // atproto: a custom redirect scheme must be the client_id host in reverse-domain order.
        let host = try #require(URL(string: BlueskyOAuthClient.clientID)?.host)
        #expect(BlueskyOAuthClient.redirectURI.hasPrefix(host.split(separator: ".").reversed().joined(separator: ".") + ":/"))
    }
}

@Suite("Bluesky timeline")
struct BlueskyTimelineTests {
    private func credentialStore(expiresAt: Date = .distantFuture) throws -> InMemoryCredentialStore {
        let store = InMemoryCredentialStore()
        let credential = BlueskyCredential(
            did: did, handle: "alice.example.com", pdsURL: pds, issuer: issuer,
            tokenEndpoint: URL(string: "https://auth.example/oauth/token")!, revocationEndpoint: nil,
            accessToken: "at-1", refreshToken: "rt-1", expiresAt: expiresAt, dpopKey: DPoPSigner.generate().rawKey
        )
        try store.save(try JSONEncoder().encode(credential), for: BlueskyCredential.key(accountID: "acct-b"))
        return store
    }

    private let source = Source(
        id: "src_b", accountID: "acct-b", feedURL: URL(string: "https://bsky.app/profile/\(did)")!,
        title: "@alice.example.com", provider: .bluesky
    )

    @Test func mapsRepostsRepliesAndLabels() throws {
        let json = """
        {"cursor":"c1","startCursor":"s9","feed":[
          {"post":\(post("p1", text: "Hello")),"reason":{"$type":"app.bsky.feed.defs#reasonRepost","by":{"did":"did:plc:bob","handle":"bob.example.com"},"indexedAt":"2026-12-10T09:00:00.000Z"}},
          {"post":\(post("p2", text: "Re")),"reply":{"parent":{"author":{"did":"did:plc:carol","handle":"carol.example.com"}},"root":{}}},
          {"post":\(post("p3", text: "Hidden", labels: #"[{"val":"!hide"}]"#))},
          {"post":\(post("p4", text: "Graphic", labels: #"[{"val":"graphic-media"}]"#))}
        ]}
        """
        let page = try JSONDecoder().decode(BlueskyTimelineResponse.self, from: Data(json.utf8))
        let items = page.feed.compactMap { BlueskyMapper.item(from: $0, sourceID: "s", ingestedAt: .now) }
        #expect(items.count == 3)
        #expect(items[0].attribution == "Reposted by @bob.example.com")
        #expect(items[0].externalID.hasSuffix("#repost:did:plc:bob"))
        #expect(items[0].publishedAt == ISO8601DateFormatter().date(from: "2026-12-10T09:00:00Z"))
        #expect(items[1].attribution == "Reply to @carol.example.com")
        #expect(items[2].contentWarning == "Labeled: graphic-media")
        #expect(items[1].author == "Alice (@alice.example.com)")
        #expect(items[1].canonicalURL?.absoluteString == "https://bsky.app/profile/\(did)/post/p2")
        #expect(items.allSatisfy { $0.title.isEmpty && !$0.isLikelyPartial })
    }

    @Test func setsRepostAndReplyFlagsFromStructuredData() throws {
        // app.bsky.feed.post `reply` (#replyRef: root/parent strong refs) is the authoritative reply
        // signal; the feed view's hydrated `reply` is also honoured.
        let replyRecord = post("p6", text: "Agreed").replacingOccurrences(
            of: #""langs":["en"]}"#,
            with: #""langs":["en"],"reply":{"root":{"uri":"at://did:plc:carol/app.bsky.feed.post/r","cid":"c1"},"parent":{"uri":"at://did:plc:carol/app.bsky.feed.post/r","cid":"c1"}}}"#
        )
        let json = """
        {"cursor":"c1","feed":[
          {"post":\(post("p5", text: "Plain"))},
          {"post":\(replyRecord)},
          {"post":\(post("p7", text: "View only")),"reply":{"parent":{"author":{"did":"did:plc:carol","handle":"carol.example.com"}},"root":{}}},
          {"post":\(replyRecord),"reason":{"$type":"app.bsky.feed.defs#reasonRepost","by":{"did":"did:plc:bob","handle":"bob.example.com"},"indexedAt":"2026-12-10T09:00:00.000Z"}}
        ]}
        """
        let page = try JSONDecoder().decode(BlueskyTimelineResponse.self, from: Data(json.utf8))
        let items = page.feed.compactMap { BlueskyMapper.item(from: $0, sourceID: "s", ingestedAt: .now) }
        #expect(items.map(\.isReply) == [false, true, true, true])
        #expect(items.map(\.isRepost) == [false, false, false, true])
        #expect(items[1].attribution == nil, "a record-only reply has no hydrated parent author to name")
    }

    @Test func firstSyncReadsOnePageAndKeepsStartCursor() async throws {
        let page = #"{"cursor":"c2","startCursor":"s1","feed":[{"post":\#(post("p1", text: "One"))}]}"#
        let http = FakeAtproto(timelinePages: [page])
        let connector = BlueskyTimelineConnector(sessions: BlueskySessionManager(http: http, credentials: try credentialStore()))
        let result = try await connector.fetch(FetchRequest(source: source))
        #expect(result.items.count == 1)
        #expect(result.nextCursor?.opaqueCursor == "s1")
        let call = try #require(http.requests.withLock { $0.last { $0.url.path.hasSuffix("getTimeline") } })
        #expect(call.headers["Authorization"] == "DPoP at-1")
        #expect(call.headers["atproto-proxy"] == "did:web:api.bsky.app#bsky_appview")
        #expect(!(call.url.query ?? "").contains("since="))
    }

    @Test func laterSyncFollowsCursorDownToSinceBoundary() async throws {
        let first = #"{"cursor":"c2","startCursor":"s2","feed":[{"post":\#(post("p9", text: "New"))}]}"#
        let last = #"{"cursor":"s1","feed":[{"post":\#(post("p8", text: "Newer than s1"))}]}"#
        let http = FakeAtproto(timelinePages: [first, last])
        let connector = BlueskyTimelineConnector(sessions: BlueskySessionManager(http: http, credentials: try credentialStore()))
        let result = try await connector.fetch(
            FetchRequest(source: source, cursor: FetchCursor(sourceID: source.id, opaqueCursor: "s1"))
        )
        #expect(result.items.map(\.sanitizedBody) == ["New", "Newer than s1"])
        #expect(result.nextCursor?.opaqueCursor == "s2")
        let queries = http.requests.withLock { $0.filter { $0.url.path.hasSuffix("getTimeline") }.compactMap(\.url.query) }
        #expect(queries.allSatisfy { $0.contains("since=s1") })
    }

    @Test func expiredTokenIsRefreshedWithRotatedRefreshToken() async throws {
        let store = try credentialStore(expiresAt: .distantPast)
        let page = #"{"startCursor":"s1","feed":[]}"#
        let http = FakeAtproto(timelinePages: [page])
        let connector = BlueskyTimelineConnector(sessions: BlueskySessionManager(http: http, credentials: store))
        _ = try await connector.fetch(FetchRequest(source: source))
        let refresh = try #require(http.requests.withLock { $0.last { $0.url.path == "/oauth/token" } })
        #expect(String(decoding: refresh.body ?? Data(), as: UTF8.self).contains("grant_type=refresh_token"))
        let saved = try JSONDecoder().decode(
            BlueskyCredential.self, from: try #require(try store.load(BlueskyCredential.key(accountID: "acct-b")))
        )
        #expect(saved.accessToken == "at-1" && saved.expiresAt > .now)
    }

    @Test func missingCredentialIsUnauthorized() async {
        let connector = BlueskyTimelineConnector(sessions: BlueskySessionManager(http: FakeAtproto(), credentials: InMemoryCredentialStore()))
        await #expect(throws: GwydionError.unauthorized) { try await connector.fetch(FetchRequest(source: source)) }
    }
}
