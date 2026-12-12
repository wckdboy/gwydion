import Foundation
import GwydionCore
import GwydionNetworking

// AT Protocol OAuth (atproto.com/specs/oauth, specs/permission) and app.bsky.feed.getTimeline
// (bluesky-social/atproto lexicons), verified 2026-12-11. See ADR-0002.

public enum BlueskyOAuthClient {
    /// Client metadata served by the static site (site/oauth/client-metadata.json).
    public static let clientID = "https://gwydion.app/oauth/client-metadata.json"
    public static let redirectURI = "app.gwydion:/oauth/bluesky"
    public static let callbackPath = "/oauth/bluesky"
    /// Least privilege: the required `atproto` scope plus one read method, instead of `transition:generic`.
    public static let scope = "atproto rpc:app.bsky.feed.getTimeline?aud=*"
    public static let appViewService = "did:web:api.bsky.app#bsky_appview"
}

/// Stored only in the `CredentialStore`.
public struct BlueskyCredential: Codable, Sendable, Equatable {
    public let did: String
    public var handle: String
    public let pdsURL: URL
    public let issuer: String
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL?
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public let dpopKey: Data

    public static func key(accountID: String) -> String { "bluesky:\(accountID)" }
}

public struct PendingBlueskyLogin: Sendable {
    public let identity: AtprotoIdentity
    public let issuer: String
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL?
    public let state: String
    public let pkce: PKCEPair
    public let dpopKey: Data
    public let authorizationURL: URL
}

struct AuthorizationServerMetadata: Decodable {
    let issuer: String
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let pushedAuthorizationRequestEndpoint: String
    let revocationEndpoint: String?
    let dpopSigningAlgValuesSupported: [String]?
}

struct TokenResponse: Decodable {
    let accessToken: String
    let tokenType: String
    let expiresIn: Int?
    let refreshToken: String?
    let scope: String?
    let sub: String?
}

/// Sends DPoP-bound requests, retrying once when the server asks for a fresh nonce.
struct DPoPTransport: Sendable {
    let http: any HTTPClient
    let nonces: DPoPNonceCache

    func send(
        method: String,
        url: URL,
        signer: DPoPSigner,
        accessToken: String? = nil,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> HTTPResponse {
        var attempt = 0
        while true {
            attempt += 1
            var allHeaders = headers
            allHeaders["DPoP"] = try signer.proof(
                method: method, url: url, nonce: await nonces.nonce(for: url), accessToken: accessToken
            )
            if let accessToken { allHeaders["Authorization"] = "DPoP \(accessToken)" }
            let response = try await http.perform(
                HTTPRequest(url: url, method: method, headers: allHeaders, body: body, validatesStatus: false)
            )
            await nonces.update(from: response.headers, for: url)
            if attempt == 1, Self.isNonceChallenge(response) { continue }
            return response
        }
    }

    static func isNonceChallenge(_ response: HTTPResponse) -> Bool {
        guard response.statusCode == 400 || response.statusCode == 401 else { return false }
        if response.headerValue(for: "WWW-Authenticate")?.contains("use_dpop_nonce") == true { return true }
        struct OAuthError: Decodable { let error: String }
        return (try? JSONDecoder().decode(OAuthError.self, from: response.body).error) == "use_dpop_nonce"
    }
}

/// Serializes token refresh per account (atproto refresh tokens are single-use).
public actor BlueskySessionManager {
    private let credentials: any CredentialStore
    private let transport: DPoPTransport
    private let clock: any Clock

    public init(http: any HTTPClient, credentials: any CredentialStore, clock: any Clock = SystemClock()) {
        self.credentials = credentials
        self.transport = DPoPTransport(http: http, nonces: DPoPNonceCache())
        self.clock = clock
    }

    func credential(accountID: String) throws -> BlueskyCredential {
        guard let data = try credentials.load(BlueskyCredential.key(accountID: accountID)),
              let credential = try? JSONDecoder().decode(BlueskyCredential.self, from: data)
        else { throw GwydionError.unauthorized }
        return credential
    }

    func store(_ credential: BlueskyCredential, accountID: String) throws {
        try credentials.save(try JSONEncoder().encode(credential), for: BlueskyCredential.key(accountID: accountID))
    }

    /// A credential whose access token is valid for at least another minute, refreshing if needed.
    func freshCredential(accountID: String, force: Bool = false) async throws -> BlueskyCredential {
        var credential = try credential(accountID: accountID)
        guard force || credential.expiresAt <= clock.now().addingTimeInterval(60) else { return credential }
        guard let refreshToken = credential.refreshToken else { throw GwydionError.unauthorized }
        let signer = try DPoPSigner(rawKey: credential.dpopKey)
        let response = try await transport.send(
            method: "POST",
            url: credential.tokenEndpoint,
            signer: signer,
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: HTTPRequest.formEncoded([
                ("grant_type", "refresh_token"),
                ("refresh_token", refreshToken),
                ("client_id", BlueskyOAuthClient.clientID),
            ])
        )
        guard (200..<300).contains(response.statusCode),
              let token = try? BlueskyAuth.decoder.decode(TokenResponse.self, from: response.body),
              token.sub == credential.did
        else { throw GwydionError.unauthorized }
        credential.accessToken = token.accessToken
        credential.refreshToken = token.refreshToken ?? credential.refreshToken
        credential.expiresAt = clock.now().addingTimeInterval(TimeInterval(token.expiresIn ?? 300))
        try store(credential, accountID: accountID)
        return credential
    }

    /// Calls an XRPC query on the user's PDS, proxied to the Bluesky AppView.
    func query(accountID: String, method nsid: String, parameters: [URLQueryItem]) async throws -> HTTPResponse {
        var credential = try await freshCredential(accountID: accountID)
        for attempt in 1...2 {
            var components = URLComponents(url: credential.pdsURL.appendingPathComponent("xrpc/\(nsid)"), resolvingAgainstBaseURL: false)!
            components.queryItems = parameters.isEmpty ? nil : parameters
            let response = try await transport.send(
                method: "GET",
                url: components.url!,
                signer: try DPoPSigner(rawKey: credential.dpopKey),
                accessToken: credential.accessToken,
                headers: ["Accept": "application/json", "atproto-proxy": BlueskyOAuthClient.appViewService]
            )
            if response.statusCode == 401, attempt == 1 {
                credential = try await freshCredential(accountID: accountID, force: true)
                continue
            }
            return try HTTPStatusMapper.validate(response)
        }
        throw GwydionError.unauthorized
    }

    func revoke(accountID: String) async {
        guard let credential = try? credential(accountID: accountID),
              let endpoint = credential.revocationEndpoint,
              let signer = try? DPoPSigner(rawKey: credential.dpopKey)
        else { return }
        _ = try? await transport.send(
            method: "POST",
            url: endpoint,
            signer: signer,
            headers: ["Content-Type": "application/x-www-form-urlencoded"],
            body: HTTPRequest.formEncoded([
                ("token", credential.refreshToken ?? credential.accessToken),
                ("client_id", BlueskyOAuthClient.clientID),
            ])
        )
    }
}

/// Sign-in steps: discovery, PAR, code exchange and verification.
public struct BlueskyAuth: Sendable {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private let http: any HTTPClient
    private let identity: AtprotoIdentityResolver
    private let transport: DPoPTransport
    private let clock: any Clock

    public init(http: any HTTPClient, clock: any Clock = SystemClock()) {
        self.http = http
        self.identity = AtprotoIdentityResolver(http: http)
        self.transport = DPoPTransport(http: http, nonces: DPoPNonceCache())
        self.clock = clock
    }

    func authorizationServer(for pds: URL) async throws -> AuthorizationServerMetadata {
        struct ProtectedResource: Decodable { let authorizationServers: [String] }
        let resource = try await http.perform(
            HTTPRequest(url: pds.appendingPathComponent(".well-known/oauth-protected-resource"), headers: ["Accept": "application/json"])
        )
        guard let servers = try? Self.decoder.decode(ProtectedResource.self, from: resource.body).authorizationServers,
              servers.count == 1, let issuerURL = URL(string: servers[0])
        else { throw GwydionError.malformed(String(localized: "The data server did not name a single sign-in server.", bundle: .module)) }
        let safeIssuer = try URLValidator.validateFetchURL(issuerURL)
        let response = try await http.perform(
            HTTPRequest(url: safeIssuer.appendingPathComponent(".well-known/oauth-authorization-server"), headers: ["Accept": "application/json"])
        )
        guard let metadata = try? Self.decoder.decode(AuthorizationServerMetadata.self, from: response.body),
              Self.origin(metadata.issuer) == Self.origin(safeIssuer.absoluteString)
        else { throw GwydionError.malformed(String(localized: "The sign-in server's metadata did not match its address.", bundle: .module)) }
        if let algs = metadata.dpopSigningAlgValuesSupported, !algs.contains("ES256") {
            throw GwydionError.unsupported(String(localized: "The sign-in server does not support ES256 DPoP.", bundle: .module))
        }
        return metadata
    }

    public func begin(handleInput: String) async throws -> PendingBlueskyLogin {
        let resolved = try await identity.resolve(handleInput: handleInput)
        let metadata = try await authorizationServer(for: resolved.pdsURL)
        guard let parURL = URL(string: metadata.pushedAuthorizationRequestEndpoint),
              let tokenURL = URL(string: metadata.tokenEndpoint),
              let authorizeURL = URL(string: metadata.authorizationEndpoint)
        else { throw GwydionError.malformed(String(localized: "Invalid sign-in server endpoints.", bundle: .module)) }

        let (signer, rawKey) = DPoPSigner.generate()
        let state = OAuthSupport.randomToken()
        let pkce = PKCEPair.generate()
        let response = try await transport.send(
            method: "POST",
            url: try URLValidator.validateFetchURL(parURL),
            signer: signer,
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: HTTPRequest.formEncoded([
                ("response_type", "code"),
                ("client_id", BlueskyOAuthClient.clientID),
                ("redirect_uri", BlueskyOAuthClient.redirectURI),
                ("scope", BlueskyOAuthClient.scope),
                ("state", state),
                ("code_challenge", pkce.challenge),
                ("code_challenge_method", "S256"),
                ("login_hint", resolved.handle),
            ])
        )
        struct PARResponse: Decodable { let requestUri: String }
        guard (200..<300).contains(response.statusCode),
              let par = try? Self.decoder.decode(PARResponse.self, from: response.body)
        else { throw GwydionError.malformed(String(localized: "The sign-in server rejected the request (HTTP \(response.statusCode)).", bundle: .module)) }

        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: BlueskyOAuthClient.clientID),
            URLQueryItem(name: "request_uri", value: par.requestUri),
        ]
        return PendingBlueskyLogin(
            identity: resolved,
            issuer: metadata.issuer,
            tokenEndpoint: tokenURL,
            revocationEndpoint: metadata.revocationEndpoint.flatMap(URL.init(string:)),
            state: state,
            pkce: pkce,
            dpopKey: rawKey,
            authorizationURL: components.url!
        )
    }

    public func complete(_ pending: PendingBlueskyLogin, callbackURL: URL) async throws -> BlueskyCredential {
        let code = try OAuthSupport.authorizationCode(
            from: callbackURL, expectedState: pending.state, expectedPath: BlueskyOAuthClient.callbackPath
        )
        let iss = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "iss" }?.value
        if let iss, iss != pending.issuer {
            throw GwydionError.malformed(String(localized: "Sign-in response came from an unexpected server.", bundle: .module))
        }
        let signer = try DPoPSigner(rawKey: pending.dpopKey)
        let response = try await transport.send(
            method: "POST",
            url: pending.tokenEndpoint,
            signer: signer,
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: HTTPRequest.formEncoded([
                ("grant_type", "authorization_code"),
                ("code", code),
                ("redirect_uri", BlueskyOAuthClient.redirectURI),
                ("client_id", BlueskyOAuthClient.clientID),
                ("code_verifier", pending.pkce.verifier),
            ])
        )
        guard (200..<300).contains(response.statusCode),
              let token = try? Self.decoder.decode(TokenResponse.self, from: response.body)
        else { throw GwydionError.unauthorized }
        guard token.tokenType.lowercased() == "dpop",
              token.scope?.split(separator: " ").contains("atproto") == true,
              token.sub == pending.identity.did
        else { throw GwydionError.malformed(String(localized: "The sign-in server returned an unexpected session.", bundle: .module)) }
        // The `sub` DID must still point at a PDS served by this authorization server.
        let pds = try await identity.pds(for: token.sub ?? "")
        let check = try await authorizationServer(for: pds)
        guard check.issuer == pending.issuer else {
            throw GwydionError.malformed(String(localized: "The account's data server does not trust this sign-in server.", bundle: .module))
        }
        return BlueskyCredential(
            did: pending.identity.did,
            handle: pending.identity.handle,
            pdsURL: pds,
            issuer: pending.issuer,
            tokenEndpoint: pending.tokenEndpoint,
            revocationEndpoint: pending.revocationEndpoint,
            accessToken: token.accessToken,
            refreshToken: token.refreshToken,
            expiresAt: clock.now().addingTimeInterval(TimeInterval(token.expiresIn ?? 300)),
            dpopKey: pending.dpopKey
        )
    }

    static func origin(_ value: String) -> String {
        guard let url = URL(string: value) else { return value }
        return DPoPNonceCache.origin(url)
    }
}

// MARK: - Timeline

struct BlueskyTimelineResponse: Decodable {
    let cursor: String?
    let startCursor: String?
    let feed: [BlueskyFeedViewPost]
}

struct BlueskyProfile: Decodable {
    let did: String
    let handle: String
    let displayName: String?
}

struct BlueskyLabel: Decodable { let val: String }

struct BlueskyFeedViewPost: Decodable {
    struct Post: Decodable {
        struct Record: Decodable {
            /// `app.bsky.feed.post#replyRef`: strong refs to the thread root and the direct parent.
            struct ReplyRef: Decodable {
                struct StrongRef: Decodable { let uri: String? }
                let root: StrongRef?
                let parent: StrongRef?
            }
            let text: String?
            let createdAt: String?
            let langs: [String]?
            let reply: ReplyRef?
        }
        /// `app.bsky.embed.images#view` or `app.bsky.embed.video#view`, or `app.bsky.embed.recordWithMedia#view`
        /// whose `media` is one of them.
        struct Embed: Decodable {
            struct AspectRatio: Decodable { let width: Int?; let height: Int? }
            struct Image: Decodable { let thumb: String?; let fullsize: String?; let alt: String?; let aspectRatio: AspectRatio? }
            /// `app.bsky.embed.video#view`: `playlist` (an HLS playlist URI, required), `thumbnail`, `alt`,
            /// `aspectRatio`, and `presentation` (known values `default` and `gif`). The lexicon declares no
            /// duration or MIME type.
            struct Video: Decodable {
                let playlist: String?
                let thumbnail: String?
                let alt: String?
                let aspectRatio: AspectRatio?
                let presentation: String?
            }
            struct Media: Decodable {
                let type: String?
                let images: [Image]?
                let playlist: String?
                let thumbnail: String?
                let alt: String?
                let aspectRatio: AspectRatio?
                let presentation: String?
                enum CodingKeys: String, CodingKey { case type = "$type", images, playlist, thumbnail, alt, aspectRatio, presentation }
            }
            let type: String?
            let images: [Image]?
            let media: Media?
            let playlist: String?
            let thumbnail: String?
            let alt: String?
            let aspectRatio: AspectRatio?
            let presentation: String?
            enum CodingKeys: String, CodingKey { case type = "$type", images, media, playlist, thumbnail, alt, aspectRatio, presentation }

            var allImages: [Image] {
                if let images { return images }
                if media?.type?.hasPrefix("app.bsky.embed.images") == true { return media?.images ?? [] }
                return []
            }

            var video: Video? {
                if type?.hasPrefix("app.bsky.embed.video") == true {
                    return Video(playlist: playlist, thumbnail: thumbnail, alt: alt, aspectRatio: aspectRatio, presentation: presentation)
                }
                if let media, media.type?.hasPrefix("app.bsky.embed.video") == true {
                    return Video(
                        playlist: media.playlist, thumbnail: media.thumbnail, alt: media.alt,
                        aspectRatio: media.aspectRatio, presentation: media.presentation
                    )
                }
                return nil
            }
        }
        let uri: String
        let author: BlueskyProfile
        let record: Record
        let embed: Embed?
        let indexedAt: String
        let labels: [BlueskyLabel]?
    }
    struct Reason: Decodable {
        let type: String
        let by: BlueskyProfile?
        let indexedAt: String?
        enum CodingKeys: String, CodingKey { case type = "$type", by, indexedAt }
    }
    struct Reply: Decodable {
        struct Parent: Decodable { let author: BlueskyProfile? }
        let parent: Parent?
    }
    let post: Post
    let reason: Reason?
    let reply: Reply?
}

public enum BlueskyMapper {
    static let hidingLabels: Set<String> = ["!hide", "!takedown"]

    static func item(from entry: BlueskyFeedViewPost, sourceID: String, ingestedAt: Date) -> FeedItem? {
        let post = entry.post
        let labels = (post.labels ?? []).map(\.val)
        if labels.contains(where: hidingLabels.contains) { return nil }
        let isRepost = entry.reason?.type == "app.bsky.feed.defs#reasonRepost"
        let externalID = isRepost ? "\(post.uri)#repost:\(entry.reason?.by?.did ?? "")" : post.uri
        let itemID = ContentHasher.stableItemID(sourceID: sourceID, externalID: externalID)

        let indexed = FeedDateParser.parse(post.indexedAt)
        var published = FeedDateParser.parse(post.record.createdAt)
        if let p = published, let i = indexed, p > i.addingTimeInterval(300) { published = i } // clamp future-dated records
        if isRepost, let reposted = FeedDateParser.parse(entry.reason?.indexedAt) { published = reposted }

        let text = (post.record.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = text.count > 220 ? String(text.prefix(219)) + "…" : text
        let rkey = post.uri.split(separator: "/").last.map(String.init) ?? ""
        let link = URL(string: "https://bsky.app/profile/\(post.author.did)/post/\(rkey)")

        var attribution: String?
        if isRepost, let by = entry.reason?.by {
            attribution = "Reposted by \(displayName(by))"
        } else if let parent = entry.reply?.parent?.author {
            attribution = "Reply to @\(parent.handle)"
        }
        let moderation = labels.filter { !$0.hasPrefix("!") }
        let images = post.embed?.allImages ?? []
        var attachments = images.compactMap { image -> Attachment? in
            guard let raw = image.fullsize, let url = URL(string: raw),
                  let safe = try? URLValidator.validateExternalLinkURL(url)
            else { return nil }
            let thumb = image.thumb.flatMap { URL(string: $0) }.flatMap { ImageReferencePolicy.displayableURL($0) }
            let alt = image.alt?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Attachment(
                id: ContentHasher.sha256Hex("\(itemID)::\(safe.absoluteString)"),
                itemID: itemID,
                mediaURL: safe,
                kind: .image,
                altText: (alt?.isEmpty ?? true) ? nil : alt,
                previewURL: thumb == safe ? nil : thumb,
                // An approximate aspect ratio, not pixels (app.bsky.embed.defs#aspectRatio).
                width: image.aspectRatio?.width,
                height: image.aspectRatio?.height
            )
        }
        // A video embed: its HLS playlist streams only from https on a public host; the thumbnail is the poster.
        if let video = post.embed?.video,
           let playlist = video.playlist.flatMap(URL.init(string:)).flatMap(MediaReferencePolicy.playableURL) {
            let alt = video.alt?.trimmingCharacters(in: .whitespacesAndNewlines)
            attachments.append(Attachment(
                id: ContentHasher.sha256Hex("\(itemID)::\(playlist.absoluteString)"),
                itemID: itemID,
                mediaURL: playlist,
                kind: .video,
                altText: (alt?.isEmpty ?? true) ? nil : alt,
                previewURL: video.thumbnail.flatMap { URL(string: $0) }.flatMap { ImageReferencePolicy.displayableURL($0) },
                width: video.aspectRatio?.width,
                height: video.aspectRatio?.height,
                loops: video.presentation == "gif"
            ))
        }
        return FeedItem(
            id: itemID,
            sourceID: sourceID,
            externalID: externalID,
            canonicalURL: link,
            author: displayName(post.author),
            publishedAt: published ?? indexed ?? ingestedAt,
            publishedAtFallback: published == nil && indexed == nil,
            ingestedAt: ingestedAt,
            title: "",
            summary: summary,
            sanitizedBody: text,
            contentHash: ContentHasher.sha256Hex(text),
            hasRemoteMedia: !attachments.isEmpty,
            isLikelyPartial: false,
            contentWarning: moderation.isEmpty ? (labels.contains("!warn") ? "Content warning" : nil) : "Labeled: \(moderation.joined(separator: ", "))",
            language: post.record.langs?.first,
            attribution: attribution,
            isRepost: isRepost,
            // The post record's `reply` ref is authoritative; the feed view's `reply` is a hydrated copy.
            isReply: post.record.reply != nil || entry.reply != nil,
            attachments: attachments
        )
    }

    static func displayName(_ profile: BlueskyProfile) -> String {
        let name = (profile.displayName ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "@\(profile.handle)" : "\(name) (@\(profile.handle))"
    }
}

/// Reads an authorized Bluesky following timeline (read-only).
public struct BlueskyTimelineConnector: FeedConnector {
    public let capabilities: ConnectorCapabilities = [.readTimeline, .auth, .pagination]
    public static let pageLimit = 50
    private let sessions: BlueskySessionManager
    private let clock: any Clock

    public init(sessions: BlueskySessionManager, clock: any Clock = SystemClock()) {
        self.sessions = sessions
        self.clock = clock
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchPage {
        guard let accountID = request.source.accountID else { throw GwydionError.unauthorized }
        let since = request.cursor?.opaqueCursor
        let budget = max(1, request.pageSize)
        var collected: [BlueskyFeedViewPost] = []
        var newestCursor: String?
        var pageCursor: String?
        repeat {
            try Task.checkCancellation()
            var params = [URLQueryItem(name: "limit", value: String(Self.pageLimit))]
            if let since { params.append(URLQueryItem(name: "since", value: since)) }
            if let pageCursor { params.append(URLQueryItem(name: "cursor", value: pageCursor)) }
            let response = try await sessions.query(accountID: accountID, method: "app.bsky.feed.getTimeline", parameters: params)
            guard let page = try? JSONDecoder().decode(BlueskyTimelineResponse.self, from: response.body) else {
                throw GwydionError.malformed(String(localized: "Unexpected timeline response from Bluesky.", bundle: .module))
            }
            if newestCursor == nil { newestCursor = page.startCursor }
            collected += page.feed
            // First sync reads one page; later syncs follow `cursor` down to the `since` boundary.
            guard since != nil, !page.feed.isEmpty, let next = page.cursor, next != since, next != pageCursor else { break }
            pageCursor = next
        } while collected.count < budget

        let now = clock.now()
        var seen = Set<String>()
        let items = collected.compactMap { entry -> FeedItem? in
            guard let item = BlueskyMapper.item(from: entry, sourceID: request.source.id, ingestedAt: now),
                  seen.insert(item.externalID).inserted
            else { return nil }
            return item
        }
        return FetchPage(
            items: items,
            nextCursor: FetchCursor(sourceID: request.source.id, opaqueCursor: newestCursor ?? since)
        )
    }
}
