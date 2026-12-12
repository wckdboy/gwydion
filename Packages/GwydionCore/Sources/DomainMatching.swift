import Foundation

/// Domain membership for host names: a host belongs to a domain when it is the domain itself or one of its
/// subdomains (`example.com` and `news.example.com` are within `example.com`; `badexample.com` is not). Shared by
/// the tracking-host, provider-switch and web-space checks so they all apply the same rule.
public enum DomainMatching {
    /// True when `host` is `domain` or a subdomain of it. `domain` is lower-case without a trailing dot; `host` is
    /// compared case-insensitively and without its trailing root dots (`music.youtube.com.` is `music.youtube.com`).
    public static func host(_ host: String, isWithin domain: String) -> Bool {
        let host = normalized(host)
        return host == domain || host.hasSuffix("." + domain)
    }

    /// True when `host` is within any of `domains`.
    public static func host(_ host: String, isWithinAnyOf domains: some Sequence<String>) -> Bool {
        let host = normalized(host)
        return domains.contains { Self.host(host, isWithin: $0) }
    }

    /// Lower-cased, without trailing root dots: the form two spellings of one DNS name share (issue #52: a trailing
    /// dot used to slip past the provider switches).
    public static func normalized(_ host: String) -> String {
        var value = mappingDotVariants(host).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    /// IDNA treats the ideographic and full-width full stops (U+3002, U+FF0E, U+FF61) as label separators, but a
    /// percent-encoded one survives `URL` parsing as is (`youtube%E3%80%82com`). Map them to "." before comparing.
    public static func mappingDotVariants(_ host: String) -> String {
        guard host.unicodeScalars.contains(where: { $0.value == 0x3002 || $0.value == 0xFF0E || $0.value == 0xFF61 }) else {
            return host
        }
        return String(String.UnicodeScalarView(host.unicodeScalars.map { scalar in
            scalar.value == 0x3002 || scalar.value == 0xFF0E || scalar.value == 0xFF61 ? "." : scalar
        }))
    }
}
