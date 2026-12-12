import Foundation
import Testing
@testable import GwydionWebSpaces

// Issue #43 / ADR-0006: suggested spaces and custom-address validation (which reuses URLValidator).

@Suite("Web space catalog")
struct WebSpaceCatalogTests {
    @Test("Every suggestion starts on an HTTPS address of its own hosts")
    func startURLsAreHTTPS() throws {
        #expect(WebSpaceCatalog.suggestions.count >= 10)
        for suggestion in WebSpaceCatalog.suggestions {
            #expect(suggestion.startURL.scheme == "https", "\(suggestion.id) must start on https")
            let host = try #require(suggestion.startURL.host(percentEncoded: false))
            #expect(WebSpaceHosts.matches(host: host, anyOf: suggestion.hosts), "\(suggestion.id) start host is not allowed")
            #expect(suggestion.startURL.user == nil && suggestion.startURL.password == nil)
            #expect(
                (try? WebSpaceAddress.validate(suggestion.startURL.absoluteString).get()) != nil,
                "\(suggestion.id) start URL fails custom-address validation"
            )
        }
    }

    @Test("Identifiers are unique, and the requested platforms are covered or explained")
    func coverage() {
        let ids = WebSpaceCatalog.suggestions.map(\.id) + WebSpaceCatalog.exclusions.map(\.id)
        #expect(Set(ids).count == ids.count)
        for requested in ["x", "instagram", "threads", "facebook", "tiktok", "linkedin", "reddit", "pinterest", "snapchat", "youtube", "twitch", "discord"] {
            #expect(ids.contains(requested), "\(requested) is neither suggested nor explained")
        }
        for exclusion in WebSpaceCatalog.exclusions {
            #expect(!exclusion.reason.isEmpty)
        }
    }

    @Test("Hosts are bare domains (no scheme, path or wildcard)")
    func hostsAreBare() {
        for host in WebSpaceCatalog.suggestions.flatMap(\.hosts) + WebSpaceCatalog.sharedSignInHosts {
            #expect(!host.contains("/") && !host.contains(":") && !host.contains("*") && host == host.lowercased(), "\(host)")
        }
    }

    @Test("A suggestion makes a new space with its own data store each time")
    func suggestionMakesSpace() {
        let suggestion = WebSpaceCatalog.suggestion(id: "instagram")!
        let a = suggestion.makeSpace(), b = suggestion.makeSpace()
        #expect(a.catalogID == "instagram")
        #expect(a.id != b.id)
        #expect(a.dataStoreID != b.dataStoreID)
    }
}

@Suite("Custom web space address")
struct WebSpaceAddressTests {
    @Test("Bare domains and HTTPS addresses are accepted as HTTPS", arguments: [
        ("example.com", "https://example.com"),
        ("  https://www.example.com/feed?x=1  ", "https://www.example.com/feed?x=1"),
        ("HTTPS://Example.com/path", "https://example.com/path"),
        ("example.com:8443/app", "https://example.com:8443/app"),
    ])
    func accepted(_ input: String, _ expected: String) {
        #expect(WebSpaceAddress.validate(input) == .success(URL(string: expected)!))
    }

    @Test("Non-HTTPS schemes are refused", arguments: [
        "http://example.com", "ftp://example.com", "javascript:alert(1)", "mailto:a@example.com", "data:text/html,hi", "file:///etc/hosts",
    ])
    func notHTTPS(_ input: String) {
        #expect(WebSpaceAddress.validate(input) == .failure(.notHTTPS))
    }

    @Test("URLValidator rules apply: private hosts and embedded credentials are refused", arguments: [
        "https://localhost/", "192.168.0.1", "https://10.1.2.3/", "router.local", "https://user:pass@example.com/",
    ])
    func unsafe(_ input: String) {
        guard case let .failure(.unsafe(message)) = WebSpaceAddress.validate(input) else {
            Issue.record("\(input) was not refused as unsafe")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test("Empty input asks for an address")
    func empty() {
        #expect(WebSpaceAddress.validate("   ") == .failure(.empty))
        #expect(!WebSpaceAddress.message(for: .empty).isEmpty)
        #expect(!WebSpaceAddress.message(for: .notHTTPS).isEmpty)
    }

    @Test("A custom space allows its site and subdomains, without www/m prefixes")
    func siteHost() {
        #expect(WebSpaceHosts.siteHost(of: URL(string: "https://www.example.com/")!) == "example.com")
        #expect(WebSpaceHosts.siteHost(of: URL(string: "https://m.example.co.uk/")!) == "example.co.uk")
        #expect(WebSpaceHosts.siteHost(of: URL(string: "https://social.example/")!) == "social.example")
        #expect(WebSpaceHosts.siteHost(of: URL(string: "https://www.com/")!) == "www.com")
        #expect(WebSpaceHosts.matches(host: "login.example.com", anyOf: ["example.com"]))
        #expect(!WebSpaceHosts.matches(host: "notexample.com", anyOf: ["example.com"]))
        #expect(WebSpaceHosts.normalized(["*.Example.com.", "example.com", ""]) == ["example.com"])
    }
}
