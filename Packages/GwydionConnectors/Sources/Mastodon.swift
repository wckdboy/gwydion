import Foundation
import GwydionCore
import GwydionNetworking

// Mastodon REST API, verified against docs.joinmastodon.org on 2026-12-11 (ADR-0002).

public struct MastodonAppRegistration: Codable, Sendable, Equatable {
    public let clientID: String
    public let clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID
        self.clientSecret = clientSecret
    }
}

/// Everything needed to call a server on the user's behalf. Stored only in the `CredentialStore`.
public struct MastodonCredential: Codable, Sendable, Equatable {
    public let serverURL: URL
    public let registration: MastodonAppRegistration
    public let accessToken: String

    public init(serverURL: URL, registration: MastodonAppRegistration, accessToken: String) {
        self.serverURL = serverURL
        self.registration = registration
        self.accessToken = accessToken
    }

    public static func key(accountID: String) -> String { "mastodon:\(accountID)" }
}

public struct MastodonAccountInfo: Decodable, Sendable, Equatable {
    public let id: String
    public let username: String
    public let acct: String
    public let displayName: String
    public let url: String?
}

/// `MediaAttachment` (https://docs.joinmastodon.org/entities/MediaAttachment/).
public struct MastodonMedia: Decodable, Sendable, Equatable {
    public struct Meta: Decodable, Sendable, Equatable {
        public struct Dimensions: Decodable, Sendable, Equatable {
            public let width: Int?
            public let height: Int?
            /// Seconds, on video, gifv and audio (`meta.original.duration`).
            public let duration: Double?

            public init(width: Int?, height: Int?, duration: Double? = nil) {
                self.width = width
                self.height = height
                self.duration = duration
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                // Each field on its own: a server that sends a string where a number is expected loses that
                // field, not the attachment's other metadata.
                width = try? container.decodeIfPresent(Int.self, forKey: .width)
                height = try? container.decodeIfPresent(Int.self, forKey: .height)
                duration = try? container.decodeIfPresent(Double.self, forKey: .duration)
            }

            private enum CodingKeys: String, CodingKey { case width, height, duration }
        }
        public let original: Dimensions?
        public let small: Dimensions?
        /// Top-level `meta.duration` (seconds), when `original` does not carry one.
        public let duration: Double?

        public init(original: Dimensions?, small: Dimensions? = nil, duration: Double? = nil) {
            self.original = original
            self.small = small
            self.duration = duration
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            original = try? container.decodeIfPresent(Dimensions.self, forKey: .original)
            small = try? container.decodeIfPresent(Dimensions.self, forKey: .small)
            duration = try? container.decodeIfPresent(Double.self, forKey: .duration)
        }

        private enum CodingKeys: String, CodingKey { case original, small, duration }
    }

    public let type: String
    public let url: String?
    /// Scaled-down preview of the attachment.
    public let previewUrl: String?
    public let description: String?
    public let meta: Meta?

    public init(type: String, url: String?, previewUrl: String? = nil, description: String?, meta: Meta? = nil) {
        self.type = type
        self.url = url
        self.previewUrl = previewUrl
        self.description = description
        self.meta = meta
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        previewUrl = try container.decodeIfPresent(String.self, forKey: .previewUrl)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        // `meta` is a free-form hash ("Metadata returned by Paperclip"); never fail a status over it.
        meta = try? container.decodeIfPresent(Meta.self, forKey: .meta)
    }

    private enum CodingKeys: String, CodingKey {
        case type, url, previewUrl, description, meta
    }
}

public struct MastodonFilterResult: Decodable, Sendable, Equatable {
    public struct Filter: Decodable, Sendable, Equatable {
        public let title: String
        public let filterAction: String?
    }
    public let filter: Filter
}

public final class MastodonStatus: Decodable, Sendable {
    public let id: String
    public let uri: String
    public let url: String?
    public let createdAt: String
    public let account: MastodonAccountInfo
    public let content: String
    public let spoilerText: String
    public let sensitive: Bool
    public let visibility: String
    public let language: String?
    /// "ID of the status being replied to" (Mastodon `Status.in_reply_to_id`); `nil` when not a reply.
    public let inReplyToId: String?
    public let reblog: MastodonStatus?
    public let mediaAttachments: [MastodonMedia]
    public let filtered: [MastodonFilterResult]?
}

public struct MastodonClient: Sendable {
    public static let redirectURI = "app.gwydion://oauth/mastodon"
    public static let callbackPath = "/oauth/mastodon"
    /// Least privilege: read the home timeline and the signed-in identity, nothing else.
    public static let scopes = "read:statuses read:accounts"
    public static let pageLimit = 40

    private let http: any HTTPClient

    public init(http: any HTTPClient) {
        self.http = http
    }

    /// Accepts `example.social`, `https://example.social/`, `alice@example.social` or `@alice@example.social`.
    public static func serverURL(from input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://"), let at = text.lastIndex(of: "@") {
            text = String(text[text.index(after: at)...])
        }
        if !text.contains("://") { text = "https://" + text }
        guard let parsed = URL(string: text), let host = parsed.host, !host.isEmpty else {
            throw GwydionError.unsafeURL(String(localized: "Enter a server name such as mastodon.social.", bundle: .module))
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host.lowercased()
        components.port = parsed.port
        guard let url = components.url else { throw GwydionError.unsafeURL(String(localized: "Invalid server name.", bundle: .module)) }
        return try URLValidator.validateFetchURL(url)
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// `failure` is a whole localized sentence per call site, so translators never see an English
    /// fragment such as "token" spliced into a translated frame.
    private func decode<T: Decodable>(
        _ type: T.Type,
        from response: HTTPResponse,
        failure: @autoclosure () -> String
    ) throws -> T {
        do {
            return try Self.decoder().decode(type, from: response.body)
        } catch {
            throw GwydionError.malformed(failure())
        }
    }

    /// Detects the server software through NodeInfo (ADR-0004). Best effort for callers: a server
    /// without NodeInfo is not an error for sign-in.
    public func detectServerSoftware(server: URL) async throws -> ServerSoftware {
        try await NodeInfoClient(http: http).detect(server: server)
    }

    /// `redirect_uris` is sent as a single string: Mastodon documents "String or Array of Strings",
    /// and GoToSocial and Pixelfed document a string (ADR-0004).
    public func registerApp(server: URL, scopes: String = MastodonClient.scopes) async throws -> MastodonAppRegistration {
        struct Body: Encodable {
            let client_name: String
            let redirect_uris: String
            let scopes: String
            let website: String
        }
        struct Response: Decodable { let clientId: String; let clientSecret: String }
        let body = try JSONEncoder().encode(
            Body(client_name: "Gwydion", redirect_uris: Self.redirectURI, scopes: scopes, website: "https://gwydion.app")
        )
        let response = try await http.perform(
            HTTPRequest(
                url: server.appendingPathComponent("api/v1/apps"),
                method: "POST",
                headers: ["Content-Type": "application/json", "Accept": "application/json"],
                body: body
            )
        )
        let decoded = try decode(
            Response.self,
            from: response,
            failure: String(localized: "Unexpected app registration response from the server.", bundle: .module)
        )
        return MastodonAppRegistration(clientID: decoded.clientId, clientSecret: decoded.clientSecret)
    }

    public func authorizationURL(
        server: URL,
        registration: MastodonAppRegistration,
        state: String,
        pkce: PKCEPair,
        scopes: String = MastodonClient.scopes
    ) -> URL {
        var components = URLComponents(url: server.appendingPathComponent("oauth/authorize"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: registration.clientID),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "force_login", value: "true"),
        ]
        return components.url!
    }

    public func exchangeCode(
        server: URL,
        registration: MastodonAppRegistration,
        code: String,
        pkce: PKCEPair
    ) async throws -> String {
        struct Response: Decodable { let accessToken: String; let tokenType: String? }
        let response = try await http.perform(
            HTTPRequest(
                url: server.appendingPathComponent("oauth/token"),
                method: "POST",
                headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
                body: HTTPRequest.formEncoded([
                    ("grant_type", "authorization_code"),
                    ("code", code),
                    ("client_id", registration.clientID),
                    ("client_secret", registration.clientSecret),
                    ("redirect_uri", Self.redirectURI),
                    ("code_verifier", pkce.verifier),
                ])
            )
        )
        let token = try decode(
            Response.self,
            from: response,
            failure: String(localized: "Unexpected token response from the server.", bundle: .module)
        )
        guard !token.accessToken.isEmpty else { throw GwydionError.malformed(String(localized: "Empty access token.", bundle: .module)) }
        return token.accessToken
    }

    public func verifyCredentials(server: URL, token: String) async throws -> MastodonAccountInfo {
        let response = try await http.perform(
            HTTPRequest(
                url: server.appendingPathComponent("api/v1/accounts/verify_credentials"),
                headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"]
            )
        )
        return try decode(
            MastodonAccountInfo.self,
            from: response,
            failure: String(localized: "Unexpected account response from the server.", bundle: .module)
        )
    }

    /// Best effort: account removal proceeds locally even if the server is unreachable.
    public func revoke(credential: MastodonCredential) async {
        _ = try? await http.perform(
            HTTPRequest(
                url: credential.serverURL.appendingPathComponent("oauth/revoke"),
                method: "POST",
                headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: HTTPRequest.formEncoded([
                    ("client_id", credential.registration.clientID),
                    ("client_secret", credential.registration.clientSecret),
                    ("token", credential.accessToken),
                ]),
                timeoutInterval: 10
            )
        )
    }

    public func homeTimeline(credential: MastodonCredential, minID: String?, limit: Int) async throws -> [MastodonStatus] {
        var components = URLComponents(
            url: credential.serverURL.appendingPathComponent("api/v1/timelines/home"),
            resolvingAgainstBaseURL: false
        )!
        var query = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), Self.pageLimit)))]
        if let minID { query.append(URLQueryItem(name: "min_id", value: minID)) }
        components.queryItems = query
        let response = try await http.perform(
            HTTPRequest(
                url: components.url!,
                headers: ["Authorization": "Bearer \(credential.accessToken)", "Accept": "application/json"]
            )
        )
        if response.statusCode == 206 {
            throw GwydionError.transient(String(localized: "Your Mastodon home timeline is being rebuilt by the server. Try again shortly.", bundle: .module))
        }
        return try decode(
            [MastodonStatus].self,
            from: response,
            failure: String(localized: "Unexpected timeline response from the server.", bundle: .module)
        )
    }

    /// Mastodon IDs are opaque strings; newer IDs sort by length, then lexically (API guidelines).
    public static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        lhs.count != rhs.count ? lhs.count > rhs.count : lhs > rhs
    }
}

/// Reads an authorized Mastodon home timeline (read-only).
public struct MastodonTimelineConnector: FeedConnector {
    public let capabilities: ConnectorCapabilities = [.readTimeline, .auth, .pagination]
    private let client: MastodonClient
    private let credentials: any CredentialStore
    private let clock: any Clock

    public init(client: MastodonClient, credentials: any CredentialStore, clock: any Clock = SystemClock()) {
        self.client = client
        self.credentials = credentials
        self.clock = clock
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchPage {
        guard let accountID = request.source.accountID,
              let data = try credentials.load(MastodonCredential.key(accountID: accountID)),
              let credential = try? JSONDecoder().decode(MastodonCredential.self, from: data)
        else { throw GwydionError.unauthorized }

        let budget = max(1, request.pageSize)
        var newest = request.cursor?.opaqueCursor
        var collected: [MastodonStatus] = []
        if newest == nil {
            collected = try await client.homeTimeline(credential: credential, minID: nil, limit: MastodonClient.pageLimit)
        } else {
            // Page forward from the stored cursor; bounded so one refresh never loops unbounded.
            while collected.count < budget, let cursor = newest {
                try Task.checkCancellation()
                let page = try await client.homeTimeline(credential: credential, minID: cursor, limit: MastodonClient.pageLimit)
                guard let pageNewest = page.map(\.id).max(by: { MastodonClient.isNewer($1, than: $0) }) else { break }
                collected += page
                guard MastodonClient.isNewer(pageNewest, than: cursor) else { break }
                newest = pageNewest
                if page.count < MastodonClient.pageLimit { break }
            }
        }
        for status in collected where newest.map({ MastodonClient.isNewer(status.id, than: $0) }) ?? true {
            newest = status.id
        }

        let now = clock.now()
        var seen = Set<String>()
        let items = collected.compactMap { status -> FeedItem? in
            guard seen.insert(status.id).inserted else { return nil }
            return MastodonMapper.item(from: status, sourceID: request.source.id, ingestedAt: now)
        }
        return FetchPage(
            items: items,
            nextCursor: FetchCursor(sourceID: request.source.id, opaqueCursor: newest)
        )
    }
}

public enum MastodonMapper {
    /// Maps a status to a feed item, or `nil` when it must not be shown: direct messages (out of
    /// scope) and statuses hidden by the user's own server-side filters.
    public static func item(from status: MastodonStatus, sourceID: String, ingestedAt: Date) -> FeedItem? {
        let original = status.reblog ?? status
        guard status.visibility != "direct", original.visibility != "direct" else { return nil }
        let filters = (status.filtered ?? []) + (original.filtered ?? [])
        if filters.contains(where: { $0.filter.filterAction == "hide" }) { return nil }

        let sanitized = HTMLSanitizer.sanitize(original.content)
        let published = FeedDateParser.parse(status.createdAt)
        var warning: String?
        if !original.spoilerText.trimmingCharacters(in: .whitespaces).isEmpty {
            warning = original.spoilerText
        } else if let filter = filters.first {
            warning = "Filtered by your server: \(filter.filter.title)"
        } else if original.sensitive {
            warning = "Marked sensitive by the author"
        }
        let link = URL(string: original.url ?? original.uri)
            .flatMap { try? URLValidator.validateExternalLinkURL($0) }
        let itemID = ContentHasher.stableItemID(sourceID: sourceID, externalID: status.id)
        let attachments = original.mediaAttachments.compactMap { media -> Attachment? in
            guard let raw = media.url, let url = URL(string: raw),
                  let safe = try? URLValidator.validateExternalLinkURL(url)
            else { return nil }
            var kind: AttachmentKind
            switch media.type {
            case "image": kind = .image
            case "video", "gifv": kind = .video
            case "audio": kind = .audio
            default: kind = .link
            }
            // Video and audio stream only from https on a public host (issue #44); anything else stays a link.
            if kind == .video || kind == .audio, MediaReferencePolicy.playableURL(safe) == nil {
                kind = .link
            }
            let isTimed = kind == .video || kind == .audio
            // Video and gifv previews are still images too; only https previews are kept.
            let preview = media.previewUrl
                .flatMap { URL(string: $0) }
                .flatMap { ImageReferencePolicy.displayableURL($0) }
            let alt = media.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Attachment(
                id: ContentHasher.sha256Hex("\(itemID)::\(safe.absoluteString)"),
                itemID: itemID,
                mediaURL: safe,
                kind: kind,
                altText: (alt?.isEmpty ?? true) ? nil : alt,
                previewURL: preview == safe ? nil : preview,
                width: media.meta?.original?.width,
                height: media.meta?.original?.height,
                durationSeconds: isTimed ? (media.meta?.original?.duration ?? media.meta?.duration) : nil,
                // `gifv`: a silent looping clip (converted GIF), shown like an animated image once tapped.
                loops: kind == .video && media.type == "gifv"
            )
        }
        return FeedItem(
            id: itemID,
            sourceID: sourceID,
            externalID: status.id,
            canonicalURL: link,
            author: displayName(original.account),
            publishedAt: published ?? ingestedAt,
            publishedAtFallback: published == nil,
            ingestedAt: ingestedAt,
            updatedAt: nil,
            title: "",
            summary: sanitized.summary,
            sanitizedBody: sanitized.plainText,
            contentHash: ContentHasher.sha256Hex(sanitized.plainText),
            hasRemoteMedia: !attachments.isEmpty || sanitized.hasRemoteMedia,
            isLikelyPartial: false,
            contentWarning: warning,
            language: original.language,
            attribution: status.reblog != nil ? "Boosted by \(displayName(status.account))" : nil,
            isRepost: status.reblog != nil,
            isReply: original.inReplyToId != nil,
            attachments: attachments
        )
    }

    static func displayName(_ account: MastodonAccountInfo) -> String {
        let name = account.displayName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "@\(account.acct)" : "\(name) (@\(account.acct))"
    }
}
