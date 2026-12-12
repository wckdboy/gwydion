import Foundation

/// Domain membership for host names: a host belongs to a domain when it is the domain itself or one of its
/// subdomains (`example.com` and `news.example.com` are within `example.com`; `badexample.com` is not). Shared by
/// the tracking-host, provider-switch and web-space checks so they all apply the same rule.
public enum DomainMatching {
    /// True when `host` is `domain` or a subdomain of it. Values are compared as given: pass lower-cased hosts.
    public static func host(_ host: String, isWithin domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    /// True when `host` is within any of `domains`.
    public static func host(_ host: String, isWithinAnyOf domains: some Sequence<String>) -> Bool {
        domains.contains { Self.host(host, isWithin: $0) }
    }
}
