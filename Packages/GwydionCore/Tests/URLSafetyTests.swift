import Foundation
import Testing
@testable import GwydionCore

@Suite("URLValidator.validateFetchURL")
struct URLValidatorFetchTests {
    private func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    @Test("Public HTTPS URLs are accepted")
    func acceptsPublicHTTPS() throws {
        let validated = try URLValidator.validateFetchURL(url("https://example.com/feed.xml"))
        #expect(validated.absoluteString == "https://example.com/feed.xml")
    }

    @Test("Only https is allowed by default", arguments: [
        "http://example.com/feed",
        "ftp://example.com/feed",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/xml,<rss/>",
        "feed://example.com/rss",
        "gopher://example.com/",
    ])
    func rejectsDisallowedSchemes(_ raw: String) throws {
        #expect(throws: GwydionError.self) {
            try URLValidator.validateFetchURL(try url(raw))
        }
    }

    @Test("http is allowed only when the policy opts in")
    func allowsHTTPWhenOptedIn() throws {
        let policy = URLSafetyPolicy(allowLocalSources: false, allowInsecureHTTP: true)
        let validated = try URLValidator.validateFetchURL(url("http://example.com/feed"), policy: policy)
        #expect(validated.scheme == "http")
        #expect(throws: GwydionError.self) {
            try URLValidator.validateFetchURL(try url("ftp://example.com/feed"), policy: policy)
        }
    }

    @Test("Embedded credentials are rejected", arguments: [
        "https://user:secret@example.com/feed",
        "https://user@example.com/feed",
        "https://:secret@example.com/feed",
    ])
    func rejectsEmbeddedCredentials(_ raw: String) throws {
        #expect(throws: GwydionError.self) {
            try URLValidator.validateFetchURL(try url(raw))
        }
    }

    @Test("URLs without a host are rejected")
    func rejectsMissingHost() throws {
        #expect(throws: GwydionError.self) {
            try URLValidator.validateFetchURL(try url("https:///feed.xml"))
        }
    }

    @Test("Private, loopback, link-local and local hosts are blocked by default", arguments: [
        "https://localhost/feed",
        "https://LOCALHOST/feed",
        "https://api.localhost/feed",
        "https://printer.local/feed",
        "https://metadata.internal/feed",
        "https://127.0.0.1/feed",
        "https://127.255.255.254/feed",
        "https://0.0.0.0/feed",
        "https://10.0.0.1/feed",
        "https://10.255.255.255/feed",
        "https://172.16.0.1/feed",
        "https://172.31.255.255/feed",
        "https://192.168.1.1/feed",
        "https://169.254.169.254/latest/meta-data",
        "https://169.254.0.1/feed",
        "https://100.64.0.1/feed",
        "https://100.127.255.255/feed",
        "https://224.0.0.1/feed",
        "https://255.255.255.255/feed",
        "https://[::1]/feed",
        "https://[::]/feed",
        "https://[0:0:0:0:0:0:0:1]/feed",
        "https://[fc00::1]/feed",
        "https://[fd12:3456:789a::1]/feed",
        "https://[fe80::1]/feed",
        "https://[febf::1]/feed",
        "https://[::ffff:127.0.0.1]/feed",
        "https://[::ffff:10.1.2.3]/feed",
        "https://[::ffff:169.254.169.254]/feed",
    ])
    func blocksPrivateHosts(_ raw: String) throws {
        #expect(throws: GwydionError.self) {
            try URLValidator.validateFetchURL(try url(raw))
        }
    }

    @Test("Public hosts adjacent to private ranges are allowed", arguments: [
        "https://8.8.8.8/feed",
        "https://9.255.255.255/feed",
        "https://11.0.0.1/feed",
        "https://100.63.255.255/feed",
        "https://100.128.0.1/feed",
        "https://169.253.1.1/feed",
        "https://172.15.255.255/feed",
        "https://172.32.0.1/feed",
        "https://192.167.1.1/feed",
        "https://223.255.255.255/feed",
        "https://[2606:4700:4700::1111]/feed",
        "https://local.example.com/feed",
        "https://example.localdomain.com/feed",
    ])
    func allowsPublicHosts(_ raw: String) throws {
        _ = try URLValidator.validateFetchURL(url(raw))
    }

    @Test("allowLocalSources lets private hosts through")
    func localSourceModeAllowsPrivateHosts() throws {
        let policy = URLSafetyPolicy(allowLocalSources: true, allowInsecureHTTP: true)
        _ = try URLValidator.validateFetchURL(url("http://192.168.1.20:8080/feed.xml"), policy: policy)
        _ = try URLValidator.validateFetchURL(url("https://printer.local/feed"), policy: policy)
        _ = try URLValidator.validateFetchURL(url("https://[::1]/feed"), policy: policy)
    }

    /// Alternate spellings of loopback/private addresses that resolvers (inet_aton/getaddrinfo)
    /// accept. If any of these pass validation, the SSRF guard can be bypassed.
    @Test("Alternate notations of private hosts are blocked", arguments: [
        "::ffff:7f00:1",
        "::ffff:a00:1",
        "127.1",
        "2130706433",
        "0x7f000001",
        "0177.0.0.1",
        "localhost.",
        "127.0.0.1.",
        "printer.local.",
    ])
    func blocksAlternatePrivateNotations(_ host: String) {
        #expect(URLValidator.isLocalOrPrivateHost(host), "host '\(host)' should be treated as private/local")
    }
}

@Suite("URLValidator.isLocalOrPrivateHost")
struct PrivateHostTests {
    @Test("Bracketed and bare IPv6 forms are recognised", arguments: [
        "::1", "[::1]", "::ffff:127.0.0.1", "[::ffff:127.0.0.1]", "fc00::1", "fd00::abcd", "FE80::1",
    ])
    func ipv6Forms(_ host: String) {
        #expect(URLValidator.isLocalOrPrivateHost(host))
    }

    @Test("Public IPv6 is not private", arguments: ["2001:4860:4860::8888", "2606:4700::1111", "::ffff:8.8.8.8"])
    func publicIPv6(_ host: String) {
        #expect(!URLValidator.isLocalOrPrivateHost(host))
    }

    @Test("Malformed dotted quads are not parsed as IPv4", arguments: ["256.0.0.1", "1.2.3", "1.2.3.4.5", "a.b.c.d"])
    func malformedIPv4IsNotPrivate(_ host: String) {
        #expect(!URLValidator.isLocalOrPrivateHost(host))
    }
}

@Suite("URLValidator.validateExternalLinkURL")
struct ExternalLinkTests {
    @Test("http and https links with a host are allowed", arguments: ["https://example.com/a", "http://example.com/b"])
    func allowsWebLinks(_ raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(try URLValidator.validateExternalLinkURL(url) == url)
    }

    @Test("Unsafe link schemes are rejected", arguments: [
        "javascript:alert(1)", "JAVASCRIPT:alert(1)", "data:text/html,<script>1</script>", "file:///etc/hosts",
        "mailto:a@example.com", "vbscript:msgbox", "https:///nohost",
    ])
    func rejectsUnsafeLinks(_ raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(throws: GwydionError.self) { try URLValidator.validateExternalLinkURL(url) }
    }
}

@Suite("URLValidator.canonicalize")
struct CanonicalizeTests {
    private func canonical(_ raw: String) throws -> String {
        URLValidator.canonicalize(try #require(URL(string: raw))).absoluteString
    }

    @Test("Strips tracking params, keeps identity params, drops fragment and default port")
    func stripsTracking() throws {
        let result = try canonical(
            "HTTPS://Example.COM:443/path/Post?utm_source=rss&id=42&fbclid=abc&page=2&UTM_Campaign=x&gclid=g#section"
        )
        #expect(result == "https://example.com/path/Post?id=42&page=2")
    }

    @Test("Removes the query entirely when only tracking params remain")
    func dropsEmptyQuery() throws {
        #expect(try canonical("https://example.com/a?utm_medium=email&mc_cid=1&igshid=2&ref_src=t") == "https://example.com/a")
    }

    @Test("Default http port is dropped but non-default ports are kept")
    func ports() throws {
        #expect(try canonical("http://example.com:80/feed") == "http://example.com/feed")
        #expect(try canonical("https://example.com:8443/feed") == "https://example.com:8443/feed")
        #expect(try canonical("http://example.com:443/feed") == "http://example.com:443/feed")
    }

    @Test("Path case and identity query values are preserved")
    func preservesPathAndValues() throws {
        #expect(try canonical("https://Example.com/Feed.XML?Category=Swift&q=a%20b") == "https://example.com/Feed.XML?Category=Swift&q=a%20b")
    }

    @Test("Canonicalization is idempotent")
    func idempotent() throws {
        let once = try canonical("https://EXAMPLE.com:443/x?utm_source=1&id=7#f")
        #expect(try canonical(once) == once)
    }
}

@Suite("ContentHasher")
struct ContentHasherTests {
    @Test("SHA-256 hex matches known vectors")
    func knownVectors() {
        #expect(ContentHasher.sha256Hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(ContentHasher.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test("Stable item IDs are deterministic and scoped by source")
    func stableItemIDs() {
        let a = ContentHasher.stableItemID(sourceID: "src_a", externalID: "guid-1")
        #expect(a == ContentHasher.stableItemID(sourceID: "src_a", externalID: "guid-1"))
        #expect(a != ContentHasher.stableItemID(sourceID: "src_b", externalID: "guid-1"))
        #expect(a != ContentHasher.stableItemID(sourceID: "src_a", externalID: "guid-2"))
        #expect(a.count == 64)
        #expect(a.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    @Test("Stable item ID is pinned (changing it would orphan stored items)")
    func stableItemIDIsPinned() {
        #expect(
            ContentHasher.stableItemID(sourceID: "src_a", externalID: "guid-1")
                == ContentHasher.sha256Hex("gwydion:item:v1:src_a::guid-1")
        )
    }

    @Test("Stable source IDs ignore tracking params, fragments and host case")
    func stableSourceIDs() throws {
        let base = ContentHasher.stableSourceID(feedURL: try #require(URL(string: "https://example.com/feed.xml")))
        let noisy = ContentHasher.stableSourceID(
            feedURL: try #require(URL(string: "HTTPS://EXAMPLE.com:443/feed.xml?utm_source=x#top"))
        )
        let other = ContentHasher.stableSourceID(feedURL: try #require(URL(string: "https://example.com/other.xml")))
        #expect(base == noisy)
        #expect(base != other)
        #expect(base.hasPrefix("src_"))
        #expect(base.count == 4 + 16)
    }
}

@Suite("Ideographic and full-width dots (review of PR #55)")
struct DotVariantTests {
    @Test func percentEncodedIdeographicDotsCannotHidePrivateAddresses() throws {
        let url = try #require(URL(string: "https://127%E3%80%820%E3%80%820%E3%80%821/"))
        #expect(throws: (any Error).self) { try URLValidator.validateFetchURL(url) }
        #expect(URLValidator.isLocalOrPrivateHost("127\u{FF0E}0\u{FF0E}0\u{FF0E}1"))
    }

    @Test func dotVariantsNormaliseForDomainMatching() {
        #expect(DomainMatching.normalized("www.youtube\u{3002}com\u{FF61}") == "www.youtube.com")
    }
}
