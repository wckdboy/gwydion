import Foundation
import GwydionCore
import Testing
@testable import GwydionWebSpaces

/// The web-space navigation rules against arbitrary addresses (issue #52): nothing outside the space's HTTPS
/// hosts loads as a page, nothing local loads at all, and no script or file scheme is ever allowed.
@Suite("Web space navigation fuzzing")
struct WebSpaceNavigationFuzzTests {
    static let space = WebSpace(title: "Social", startURL: URL(string: "https://social.example/")!, allowedHosts: ["social.example", "cdn.social.example"])

    static let schemes = ["https", "HTTPS", "http", "javascript", "data", "blob", "file", "about", "ftp", "ws", "wss", "mailto", "tel", "intent", "x-app", ""]
    static let hosts = [
        "social.example", "SOCIAL.EXAMPLE.", "m.social.example", "cdn.social.example", "evil.example", "social.example.evil.example",
        "evilsocial.example", "127.0.0.1", "0x7f.1", "2130706433", "[::1]", "[::ffff:10.0.0.1]", "localhost", "printer.local",
        "169.254.169.254", "１２７.０.０.１", "social.example%2F.evil.example", "", "accounts.google.com", "%31%30.0.0.1",
    ]
    static let tails = ["", "/", "/path?q=1", "#x", "/../..", ":443/", ":8080/x", "@evil.example/", "\\@evil.example"]

    static func randomURL(using rng: inout SeededGenerator) -> URL? {
        let scheme = schemes.randomElement(using: &rng)!
        if ["javascript", "data", "mailto", "tel", "about"].contains(scheme), Bool.random(using: &rng) {
            return URL(string: scheme + ":" + ["alert(1)", "text/html,<script>1</script>", "blank", "srcdoc", "a@b.c", "+4512345678", "//social.example/"].randomElement(using: &rng)!)
        }
        let userinfo = ["", "user@", "social.example@"].randomElement(using: &rng)!
        return URL(string: scheme + "://" + userinfo + hosts.randomElement(using: &rng)! + tails.randomElement(using: &rng)!)
    }

    @Test("Every decision keeps the space's rules", arguments: 0..<3)
    func decisionsKeepTheRules(seed: UInt64) {
        var rng = SeededGenerator(seed: 0x5BAC_0000 + seed)
        let policy = WebSpaceNavigationPolicy(space: Self.space)
        let targets: [WebSpaceNavigationRequest.Target] = [.mainFrame, .subframe, .newWindow]
        let openers: [WebSpaceNavigationRequest.Opener] = [.mainFrame, .subframe(host: "social.example"), .subframe(host: "ads.example"), .subframe(host: "")]
        for round in 0..<3_000 {
            let url = Self.randomURL(using: &rng)
            let request = WebSpaceNavigationRequest(
                url: url, target: targets.randomElement(using: &rng)!, isUserAction: Bool.random(using: &rng),
                isDownload: Int.random(in: 0..<8, using: &rng) == 0, opener: openers.randomElement(using: &rng)!
            )
            let decision = policy.decide(request)
            let context = "round \(round): \(url?.absoluteString ?? "nil") \(request.target) → \(decision)"
            let scheme = url?.scheme?.lowercased() ?? ""
            let host = url?.host(percentEncoded: false) ?? ""
            let isBlank = url == nil || ["about:blank", "about:srcdoc"].contains(url?.absoluteString.lowercased() ?? "")

            switch decision {
            case .allow:
                if isBlank { break }
                if request.target == .subframe {
                    #expect(["https", "data", "blob"].contains(scheme), "\(context)")
                } else {
                    #expect(scheme == "https" && Self.space.allows(host: host), "\(context)")
                }
                if scheme == "https" { #expect(!URLValidator.isLocalOrPrivateHost(host), "\(context)") }
            case .openPopup:
                #expect(request.target == .newWindow, "\(context)")
                if !isBlank {
                    #expect(scheme == "https" && Self.space.allows(host: host) && !URLValidator.isLocalOrPrivateHost(host), "\(context)")
                } else if case let .subframe(opener) = request.opener {
                    #expect(Self.space.allows(host: opener), "\(context)")
                }
            case let .askToLeave(target, reason):
                #expect(request.target != .subframe || reason == .download, "\(context)")
                #expect(!["javascript", "file", "data", "blob", "ftp", "ws", "wss"].contains(target.scheme?.lowercased() ?? ""), "\(context)")
                if ["https", "http"].contains(scheme) { #expect(!URLValidator.isLocalOrPrivateHost(host), "\(context)") }
                if reason == .otherApp { #expect(request.isUserAction, "\(context)") }
            case .block:
                break
            }
        }
    }

    @Test("An http address without a host is refused, not offered to Safari (found by fuzzing, issue #52)")
    func hostlessHTTP() throws {
        let policy = WebSpaceNavigationPolicy(space: Self.space)
        for address in ["http://", "http:///path", "http://#x"] {
            let url = try #require(URL(string: address))
            #expect(policy.decide(WebSpaceNavigationRequest(url: url, target: .mainFrame, isUserAction: true)) == .block(.missingURL))
            #expect(policy.decide(WebSpaceNavigationRequest(url: url, target: .newWindow)) == .block(.missingURL))
        }
    }

    @Test("Host matching accepts only the allowed hosts and their subdomains")
    func hostMatching() {
        var rng = SeededGenerator(seed: 0x5BAC_0100)
        let labels = ["social", "example", "evil", "cdn", "m", "", "SOCIAL", "xn--sxample-9va", "social-example", "*"]
        for _ in 0..<5_000 {
            let host = (0..<Int.random(in: 1...4, using: &rng)).map { _ in labels.randomElement(using: &rng)! }.joined(separator: ".")
                + String(repeating: ".", count: Int.random(in: 0...2, using: &rng))
            guard Self.space.allows(host: host) else { continue }
            var cleaned = host.lowercased()
            while cleaned.hasSuffix(".") { cleaned.removeLast() }
            let entries = Self.space.allowedHosts + WebSpaceCatalog.sharedSignInHosts
            #expect(entries.contains { cleaned == $0 || cleaned.hasSuffix("." + $0) }, "\(host)")
        }
    }

    @Test("Typed addresses never validate to an unsafe space")
    func typedAddresses() {
        var rng = SeededGenerator(seed: 0x5BAC_0200)
        let pieces = ["https://", "http://", "javascript:", "social.example", "127.0.0.1", "localhost", "[::1]", "@", ":", "/", "evil.example",
                      " ", "%00", "user:pw@", "0x7f.1", "data:", "１２７.０.０.１", "#", "?"]
        for _ in 0..<5_000 {
            let input = (0..<Int.random(in: 1...5, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
            guard case let .success(url) = WebSpaceAddress.validate(input) else { continue }
            #expect(url.scheme == "https", "\(input)")
            #expect(url.user == nil && url.password == nil, "\(input)")
            #expect(!URLValidator.isLocalOrPrivateHost(url.host(percentEncoded: false) ?? ""), "\(input) → \(url)")
        }
    }
}
