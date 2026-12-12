import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#endif

public struct URLSafetyPolicy: Sendable, Equatable {
    public let allowLocalSources: Bool
    public let allowInsecureHTTP: Bool

    public init(allowLocalSources: Bool = false, allowInsecureHTTP: Bool = false) {
        self.allowLocalSources = allowLocalSources
        self.allowInsecureHTTP = allowInsecureHTTP
    }

    public static let `default` = URLSafetyPolicy(allowLocalSources: false, allowInsecureHTTP: false)
}

public enum URLValidator {
    private static let trackingQueryPrefixes = ["utm_"]
    private static let trackingQueryExact: Set<String> = [
        "fbclid",
        "gclid",
        "dclid",
        "mc_cid",
        "mc_eid",
        "igshid",
        "ref_src",
    ]

    public static func validateFetchURL(
        _ url: URL,
        policy: URLSafetyPolicy = .default
    ) throws -> URL {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased()
        else {
            throw GwydionError.unsafeURL(String(localized: "Missing URL scheme.", bundle: .module))
        }

        let allowedSchemes: Set<String> = policy.allowInsecureHTTP ? ["https", "http"] : ["https"]
        guard allowedSchemes.contains(scheme) else {
            throw GwydionError.unsafeURL(String(localized: "Scheme '\(scheme)' is not permitted for feed fetching.", bundle: .module))
        }

        guard components.user == nil && components.password == nil else {
            throw GwydionError.unsafeURL(String(localized: "Embedded credentials in URL are not permitted.", bundle: .module))
        }

        guard let host = components.host?.lowercased(), !host.isEmpty else {
            throw GwydionError.unsafeURL(String(localized: "URL must include a valid host.", bundle: .module))
        }

        if !policy.allowLocalSources && isLocalOrPrivateHost(host) {
            throw GwydionError.unsafeURL(String(localized: "Private or local network host '\(host)' is blocked by default.", bundle: .module))
        }

        guard let normalized = components.url else {
            throw GwydionError.unsafeURL(String(localized: "Unable to normalize URL.", bundle: .module))
        }
        return normalized
    }

    public static func validateExternalLinkURL(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            throw GwydionError.unsafeURL(String(localized: "External links must use http or https.", bundle: .module))
        }
        guard let host = url.host, !host.isEmpty else {
            throw GwydionError.unsafeURL(String(localized: "External link must include a host.", bundle: .module))
        }
        return url
    }

    /// Normalizes scheme, host, default port, and removes known ad-tracking parameters
    /// while preserving query parameters that carry identity or content selection.
    public static func canonicalize(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url
        }
        if let scheme = components.scheme?.lowercased() {
            components.scheme = scheme
            if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
                components.port = nil
            }
        }
        if let host = components.host?.lowercased() {
            components.host = host
        }
        if let queryItems = components.queryItems {
            let kept = queryItems.filter { item in
                let key = item.name.lowercased()
                if trackingQueryExact.contains(key) { return false }
                if trackingQueryPrefixes.contains(where: { key.hasPrefix($0) }) { return false }
                return true
            }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        components.fragment = nil
        return components.url ?? url
    }

    /// True for hosts that name loopback, private, link-local, shared, reserved or multicast
    /// addresses, in any notation the system resolver accepts (e.g. `127.1`, `2130706433`,
    /// `0x7f000001`, `0177.0.0.1`, `::ffff:7f00:1`), and for local-only names. A trailing root dot
    /// (`localhost.`) is ignored. Note: this is a syntactic check; DNS names that *resolve* to
    /// private addresses are not detected here (documented residual risk, ADR-0001).
    public static func isLocalOrPrivateHost(_ rawHost: String) -> Bool {
        var host = DomainMatching.mappingDotVariants(rawHost).trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty { return true }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa")
            || host == "ip6-localhost"
            || host == "ip6-loopback"
        {
            return true
        }

        if let v4 = parseIPv4(host) { return isPrivateIPv4(v4) }
        if let v6 = parseIPv6(host) { return isPrivateIPv6(v6) }
        return false
    }

    /// True when a resolved address is loopback, private, link-local, shared, reserved or multicast
    /// (including IPv4-mapped, IPv4-compatible and NAT64 forms of such IPv4 addresses).
    public static func isPrivateAddress(_ address: IPAddress) -> Bool {
        switch address {
        case let .v4(value): return isPrivateIPv4(value)
        case let .v6(bytes): return isPrivateIPv6(bytes)
        }
    }

    /// Parses IPv4 with the same rules as `inet_aton` (1–4 parts; decimal, octal or hex).
    static func parseIPv4(_ host: String) -> UInt32? {
        guard !host.isEmpty, host.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == "x") }) else {
            return nil
        }
        var addr = in_addr()
        guard inet_aton(host, &addr) != 0 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func parseIPv6(_ host: String) -> [UInt8]? {
        guard host.contains(":") else { return nil }
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func isPrivateIPv4(_ ip: UInt32) -> Bool {
        let a = ip >> 24
        let b = (ip >> 16) & 0xFF
        let c = (ip >> 8) & 0xFF
        if a == 0 || a == 10 || a == 127 { return true }          // this-network, private, loopback
        if a == 100 && (64...127).contains(b) { return true }      // 100.64/10 shared (CGNAT)
        if a == 169 && b == 254 { return true }                    // link-local / cloud metadata
        if a == 172 && (16...31).contains(b) { return true }       // 172.16/12
        if a == 192 && b == 168 { return true }                    // 192.168/16
        if a == 192 && b == 0 && c == 0 { return true }            // 192.0.0/24 IETF protocol
        if a == 198 && (b == 18 || b == 19) { return true }        // 198.18/15 benchmarking
        if a >= 224 { return true }                                // multicast, reserved, broadcast
        return false
    }

    static func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        let embeddedV4 = UInt32(bytes[12]) << 24 | UInt32(bytes[13]) << 16 | UInt32(bytes[14]) << 8 | UInt32(bytes[15])
        let firstTenZero = bytes[0..<10].allSatisfy { $0 == 0 }
        if firstTenZero && bytes[10] == 0 && bytes[11] == 0 {
            // :: , ::1 and deprecated IPv4-compatible ::a.b.c.d
            return embeddedV4 <= 1 || isPrivateIPv4(embeddedV4)
        }
        if firstTenZero && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return isPrivateIPv4(embeddedV4)                       // ::ffff:a.b.c.d (IPv4-mapped)
        }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            return isPrivateIPv4(embeddedV4)                       // 64:ff9b::/96 NAT64
        }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10 link-local
        if (bytes[0] & 0xFE) == 0xFC { return true }               // fc00::/7 unique local
        if bytes[0] == 0xFF { return true }                        // ff00::/8 multicast
        return false
    }
}

/// A resolved network address (host byte order for IPv4; 16 network-order bytes for IPv6).
public enum IPAddress: Sendable, Equatable, Hashable {
    case v4(UInt32)
    case v6([UInt8])
}

public enum ContentHasher {
    public static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        // Lower-case hex, two digits per byte (the same text `String(format: "%02x")` produced, without a
        // format-string parse per byte: ~10% of feed parsing time; issue #51).
        let digits = Array("0123456789abcdef".utf8)
        var hex = [UInt8]()
        hex.reserveCapacity(SHA256.byteCount * 2)
        for byte in digest {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    public static func stableItemID(sourceID: String, externalID: String) -> String {
        sha256Hex("gwydion:item:v1:\(sourceID)::\(externalID)")
    }

    public static func stableSourceID(feedURL: URL) -> String {
        let canonical = URLValidator.canonicalize(feedURL).absoluteString
        return "src_" + String(sha256Hex("gwydion:source:v1:\(canonical)").prefix(16))
    }
}
