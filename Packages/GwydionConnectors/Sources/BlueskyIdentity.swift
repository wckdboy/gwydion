import Foundation
import GwydionCore
import GwydionNetworking

/// Resolved AT Protocol identity (atproto.com specs: handle, DID, OAuth §identity).
public struct AtprotoIdentity: Sendable, Equatable {
    public let did: String
    public let handle: String
    public let pdsURL: URL
}

/// Handle → DID → DID document → PDS, verified bidirectionally. Uses only public, unauthenticated
/// endpoints; no Gwydion server is involved.
public struct AtprotoIdentityResolver: Sendable {
    /// Public AppView used only as a fallback for handles verified by DNS TXT records, which a
    /// mobile app cannot query directly. The result is still verified against the DID document.
    public static let fallbackResolver = URL(string: "https://public.api.bsky.app")!
    public static let plcDirectory = URL(string: "https://plc.directory")!

    private let http: any HTTPClient

    public init(http: any HTTPClient) {
        self.http = http
    }

    public static func normalizeHandle(_ input: String) throws -> String {
        var handle = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if handle.hasPrefix("@") { handle.removeFirst() }
        if handle.hasPrefix("at://") { handle.removeFirst(5) }
        let labels = handle.split(separator: ".", omittingEmptySubsequences: false)
        let validLabel: (Substring) -> Bool = { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        guard handle.count <= 253, labels.count >= 2, labels.allSatisfy(validLabel),
              labels.last?.first?.isLetter == true
        else { throw GwydionError.malformed(String(localized: "Enter a Bluesky handle such as alice.bsky.social.", bundle: .module)) }
        return handle
    }

    public func resolve(handleInput: String) async throws -> AtprotoIdentity {
        let handle = try Self.normalizeHandle(handleInput)
        let did = try await resolveHandle(handle)
        let document = try await didDocument(did)
        guard document.alsoKnownAs?.contains("at://\(handle)") == true else {
            throw GwydionError.malformed(String(localized: "The handle \(handle) is not confirmed by its identity document.", bundle: .module))
        }
        return AtprotoIdentity(did: did, handle: handle, pdsURL: try document.pdsURL())
    }

    /// Resolves a DID to its current PDS (used to verify the token `sub` after sign-in).
    public func pds(for did: String) async throws -> URL {
        try await didDocument(did).pdsURL()
    }

    private func resolveHandle(_ handle: String) async throws -> String {
        if let url = URL(string: "https://\(handle)/.well-known/atproto-did"),
           let response = try? await http.perform(HTTPRequest(url: url, headers: ["Accept": "text/plain"], timeoutInterval: 10, maxResponseBytes: 2048)),
           let did = String(data: response.body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           Self.isValidDID(did)
        {
            return did
        }
        var components = URLComponents(
            url: Self.fallbackResolver.appendingPathComponent("xrpc/com.atproto.identity.resolveHandle"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "handle", value: handle)]
        struct Response: Decodable { let did: String }
        let response = try await http.perform(HTTPRequest(url: components.url!, headers: ["Accept": "application/json"]))
        guard let did = try? JSONDecoder().decode(Response.self, from: response.body).did, Self.isValidDID(did) else {
            throw GwydionError.notFound(String(localized: "No Bluesky account was found for \(handle).", bundle: .module))
        }
        return did
    }

    struct DIDDocument: Decodable {
        struct Service: Decodable {
            let id: String
            let type: String
            let serviceEndpoint: String
        }
        let id: String
        let alsoKnownAs: [String]?
        let service: [Service]?

        func pdsURL() throws -> URL {
            guard let service = service?.first(where: { ($0.id == "#atproto_pds" || $0.id.hasSuffix("#atproto_pds")) && $0.type == "AtprotoPersonalDataServer" }),
                  let url = URL(string: service.serviceEndpoint)
            else { throw GwydionError.malformed(String(localized: "The account's identity document lists no data server.", bundle: .module)) }
            return try URLValidator.validateFetchURL(url)
        }
    }

    private func didDocument(_ did: String) async throws -> DIDDocument {
        let url: URL
        if did.hasPrefix("did:plc:") {
            url = Self.plcDirectory.appendingPathComponent(did)
        } else if did.hasPrefix("did:web:"), let host = did.split(separator: ":").last, !host.contains("%") {
            guard let web = URL(string: "https://\(host)/.well-known/did.json") else {
                throw GwydionError.malformed(String(localized: "Unsupported DID.", bundle: .module))
            }
            url = web
        } else {
            throw GwydionError.unsupported(String(localized: "Unsupported DID method.", bundle: .module))
        }
        let response = try await http.perform(HTTPRequest(url: url, headers: ["Accept": "application/json"]))
        guard let document = try? JSONDecoder().decode(DIDDocument.self, from: response.body), document.id == did else {
            throw GwydionError.malformed(String(localized: "Invalid identity document for \(did).", bundle: .module))
        }
        return document
    }

    static func isValidDID(_ value: String) -> Bool {
        (value.hasPrefix("did:plc:") || value.hasPrefix("did:web:")) && value.count <= 2048
            && value.allSatisfy { $0.isASCII && !$0.isWhitespace }
    }
}
