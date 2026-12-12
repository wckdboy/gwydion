import Foundation
import GwydionCore

/// A web space: one website opened in its own isolated browser surface (GWYDION.md §§7, 9; ADR-0005).
///
/// The space owns a persistent website data store, named by `dataStoreID`, so its sign-in and cookies survive
/// relaunches and are never shared with another space or with Safari. Gwydion never reads that store; it can only
/// delete it as a whole.
public struct WebSpace: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var title: String
    /// Always `https`, validated by `WebSpaceAddress.validate`.
    public var startURL: URL
    /// Hosts (and their subdomains) that open inside the space. Anything else leaves it, after asking.
    public var allowedHosts: [String]
    /// Identifier of the space's persistent website data store. Replaced on "Sign out and clear data".
    public var dataStoreID: UUID
    /// Catalog entry this space was created from, or `nil` for a custom website.
    public var catalogID: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        startURL: URL,
        allowedHosts: [String],
        dataStoreID: UUID = UUID(),
        catalogID: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.startURL = startURL
        self.allowedHosts = WebSpaceHosts.normalized(allowedHosts)
        self.dataStoreID = dataStoreID
        self.catalogID = catalogID
        self.createdAt = createdAt
    }

    /// The host shown in the browser's origin bar before anything has loaded.
    public var displayHost: String {
        startURL.host(percentEncoded: false) ?? startURL.absoluteString
    }

    /// True when `host` belongs to this space (one of its allowed hosts or a subdomain of one).
    public func allows(host: String) -> Bool {
        WebSpaceHosts.matches(host: host, anyOf: allowedHosts + WebSpaceCatalog.sharedSignInHosts)
    }
}

/// Host matching for web spaces: a host matches an entry when it equals it or is a subdomain of it.
public enum WebSpaceHosts {
    /// Lowercased, without a trailing root dot or a leading `*.`; empty and duplicate entries removed.
    public static func normalized(_ hosts: [String]) -> [String] {
        var seen = Set<String>()
        return hosts.compactMap { raw in
            let host = clean(raw)
            guard !host.isEmpty, seen.insert(host).inserted else { return nil }
            return host
        }
    }

    public static func matches(host rawHost: String, anyOf entries: [String]) -> Bool {
        let host = clean(rawHost)
        guard !host.isEmpty else { return false }
        return entries.contains { entry in
            let entry = clean(entry)
            return !entry.isEmpty && (host == entry || host.hasSuffix("." + entry))
        }
    }

    /// The host a custom space allows by default: the address's host without a `www.`, `m.` or `mobile.` prefix,
    /// so `https://www.example.com` also allows `example.com` and `login.example.com`.
    public static func siteHost(of url: URL) -> String? {
        guard var host = url.host(percentEncoded: false).map(clean), !host.isEmpty else { return nil }
        for prefix in ["www.", "m.", "mobile."] where host.hasPrefix(prefix) && host.dropFirst(prefix.count).contains(".") {
            host.removeFirst(prefix.count)
            break
        }
        return host
    }

    private static func clean(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("*.") { host.removeFirst(2) }
        while host.hasSuffix(".") { host.removeLast() }
        while host.hasPrefix(".") { host.removeFirst() }
        return host
    }
}

/// Validation of an address the user types for a custom space.
public enum WebSpaceAddress {
    public enum Failure: Error, Equatable, Sendable {
        case empty
        /// `http` or another scheme: spaces open only secure websites.
        case notHTTPS
        /// Rejected by `URLValidator` (private or local host, embedded credentials, no host, …), with its message.
        case unsafe(String)
    }

    /// Accepts `example.com`, `https://example.com/path`; refuses `http://`, other schemes, private or local hosts
    /// and embedded credentials (the shared `URLValidator` rules). Returns the canonical HTTPS URL.
    public static func validate(_ input: String) -> Result<URL, Failure> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        let candidate: String
        if let schemeEnd = trimmed.range(of: "://") {
            guard trimmed[..<schemeEnd.lowerBound].lowercased() == "https" else { return .failure(.notHTTPS) }
            candidate = trimmed
        } else if hasNonWebScheme(trimmed) {
            // `mailto:…`, `javascript:…`, `data:…` and other scheme-only inputs.
            return .failure(.notHTTPS)
        } else {
            candidate = "https://" + trimmed
        }
        guard let url = URL(string: candidate), url.host(percentEncoded: false)?.isEmpty == false else {
            return .failure(.unsafe(String(localized: "Enter a website address, like example.com.", bundle: .module)))
        }
        do {
            let validated = try URLValidator.validateFetchURL(url)
            return .success(URLValidator.canonicalize(validated))
        } catch let GwydionError.unsafeURL(message) {
            return .failure(.unsafe(message))
        } catch {
            return .failure(.unsafe(error.localizedDescription))
        }
    }

    /// `name:rest` where `name` looks like a URL scheme (no dot) and `rest` is not a port number (`host:8443`).
    private static func hasNonWebScheme(_ input: String) -> Bool {
        guard let colon = input.firstIndex(of: ":") else { return false }
        let name = input[..<colon]
        let rest = input[input.index(after: colon)...].prefix { $0 != "/" }
        guard let first = name.first, first.isLetter,
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" })
        else { return false }
        return rest.isEmpty || !rest.allSatisfy(\.isNumber)
    }

    /// A user-facing explanation for a validation failure.
    public static func message(for failure: Failure) -> String {
        switch failure {
        case .empty:
            String(localized: "Enter a website address, like example.com.", bundle: .module)
        case .notHTTPS:
            String(localized: "Spaces open only secure websites, whose address starts with https.", bundle: .module)
        case let .unsafe(message):
            message
        }
    }
}
