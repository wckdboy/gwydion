import Foundation
import GwydionCore
import GwydionNetworking

/// Server software families Gwydion knows by their NodeInfo `software.name` (ADR-0003).
public enum FediverseSoftware: String, Sendable, Codable, CaseIterable, Hashable {
    case mastodon
    case gotosocial
    case pixelfed
    case pleroma
    case akkoma
    case lemmy
    case peertube
    case other
}

/// Whether a server's own documentation states compatibility with the Mastodon client API calls
/// `MastodonClient` makes (ADR-0003).
public enum MastodonAPICompatibility: Sendable, Equatable, Hashable {
    /// Documented. `scopes` is the narrowest read scope set those docs support.
    case documented(scopes: String)
    /// The server's API is documented as its own, different API; sign-in through the Mastodon flow fails.
    case incompatible
    /// Not documented either way (unknown software, or NodeInfo unavailable). Sign-in is attempted.
    case unverified

    public var scopes: String {
        if case let .documented(scopes) = self { return scopes }
        return MastodonClient.scopes
    }
}

/// Server software as reported by NodeInfo. `displayName` is a proper name and not localized.
public struct ServerSoftware: Sendable, Equatable, Hashable {
    /// Raw NodeInfo `software.name` (`^[a-z0-9-]+$`).
    public let name: String
    public let version: String?
    public let kind: FediverseSoftware

    public init(name: String, version: String?, repository: String? = nil) {
        self.name = name
        self.version = version
        self.kind = Self.kind(name: name, repository: repository)
    }

    public var displayName: String {
        switch kind {
        case .mastodon: return "Mastodon"
        case .gotosocial: return "GoToSocial"
        case .pixelfed: return "Pixelfed"
        case .pleroma: return "Pleroma"
        case .akkoma: return "Akkoma"
        case .lemmy: return "Lemmy"
        case .peertube: return "PeerTube"
        case .other: return name
        }
    }

    public var mastodonAPI: MastodonAPICompatibility {
        switch kind {
        case .mastodon, .gotosocial, .pleroma, .akkoma:
            return .documented(scopes: MastodonClient.scopes)
        case .pixelfed:
            // Pixelfed documents its Mastodon-compatible endpoints with scope `read` only.
            return .documented(scopes: "read")
        case .lemmy, .peertube:
            return .incompatible
        case .other:
            return .unverified
        }
    }

    static func kind(name: String, repository: String?) -> FediverseSoftware {
        switch name {
        case "mastodon": return .mastodon
        case "gotosocial": return .gotosocial
        case "pixelfed": return .pixelfed
        case "akkoma": return .akkoma
        case "lemmy": return .lemmy
        case "peertube": return .peertube
        case "pleroma":
            // Akkoma's own NodeInfo docs show `"name": "pleroma"` with an akkoma.dev repository.
            return repository?.lowercased().contains("akkoma") == true ? .akkoma : .pleroma
        default: return .other
        }
    }
}

/// NodeInfo discovery (nodeinfo.diaspora.software protocol, schema 2.0/2.1): `GET /.well-known/nodeinfo`,
/// follow the highest supported schema link, read `software`. All requests go through `HTTPClient`.
public struct NodeInfoClient: Sendable {
    static let schemaRels = [
        "http://nodeinfo.diaspora.software/ns/schema/2.1",
        "http://nodeinfo.diaspora.software/ns/schema/2.0",
    ]
    static let maxDocumentBytes = 64 * 1024

    private let http: any HTTPClient
    private let policy: URLSafetyPolicy

    public init(http: any HTTPClient, policy: URLSafetyPolicy = .default) {
        self.http = http
        self.policy = policy
    }

    public func detect(server: URL) async throws -> ServerSoftware {
        guard let host = server.host else { throw GwydionError.unsafeURL(String(localized: "Invalid server name.", bundle: .module)) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = server.port
        components.path = "/.well-known/nodeinfo"
        guard let wellKnown = components.url else { throw GwydionError.unsafeURL(String(localized: "Invalid server name.", bundle: .module)) }
        let index = try await http.perform(
            HTTPRequest(
                url: try URLValidator.validateFetchURL(wellKnown, policy: policy),
                headers: ["Accept": "application/json"],
                timeoutInterval: 10,
                maxResponseBytes: Self.maxDocumentBytes
            )
        )
        let documentURL = try Self.documentURL(fromIndex: index.body, policy: policy)
        let document = try await http.perform(
            HTTPRequest(url: documentURL, headers: ["Accept": "application/json"], timeoutInterval: 10, maxResponseBytes: Self.maxDocumentBytes)
        )
        return try Self.software(fromDocument: document.body)
    }

    /// The link to the highest NodeInfo schema version Gwydion reads (2.1, then 2.0).
    static func documentURL(fromIndex data: Data, policy: URLSafetyPolicy = .default) throws -> URL {
        struct Index: Decodable {
            struct Link: Decodable { let rel: String; let href: String }
            let links: [Link]
        }
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else {
            throw GwydionError.malformed(String(localized: "The server's NodeInfo index is not valid.", bundle: .module))
        }
        for rel in schemaRels {
            if let link = index.links.first(where: { $0.rel == rel }), let url = URL(string: link.href) {
                return try URLValidator.validateFetchURL(url, policy: policy)
            }
        }
        throw GwydionError.unsupported(String(localized: "The server does not publish a supported NodeInfo version.", bundle: .module))
    }

    static func software(fromDocument data: Data) throws -> ServerSoftware {
        struct Document: Decodable {
            struct Software: Decodable { let name: String; let version: String?; let repository: String? }
            let software: Software
        }
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
              Self.isValidName(document.software.name)
        else {
            throw GwydionError.malformed(String(localized: "The server's NodeInfo document is not valid.", bundle: .module))
        }
        let version = document.software.version.map { String($0.prefix(64)) }
        return ServerSoftware(name: document.software.name, version: version, repository: document.software.repository)
    }

    /// Schema 2.0/2.1: `software.name` matches `^[a-z0-9-]+$`.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }
}
