import Foundation
import Testing
@testable import GwydionWebSpaces

// Issue #43 / ADR-0005: navigation rules for a web space. Pure logic; no web view, no network.

private func url(_ string: String) -> URL { URL(string: string)! }

private let xSpace = WebSpaceCatalog.suggestion(id: "x")!.makeSpace()
private let policy = WebSpaceNavigationPolicy(space: xSpace)

private func main(_ string: String, tap: Bool = false) -> WebSpaceNavigationDecision {
    policy.decide(WebSpaceNavigationRequest(url: url(string), target: .mainFrame, isUserAction: tap))
}

private func frame(_ string: String) -> WebSpaceNavigationDecision {
    policy.decide(WebSpaceNavigationRequest(url: url(string), target: .subframe))
}

private func window(_ string: String?, tap: Bool = true) -> WebSpaceNavigationDecision {
    policy.decide(WebSpaceNavigationRequest(url: string.map(url), target: .newWindow, isUserAction: tap))
}

@Suite("Web space navigation policy")
struct WebSpaceNavigationPolicyTests {
    @Test("Pages on the space's hosts and their subdomains load in place", arguments: [
        "https://x.com/home",
        "https://mobile.x.com/",
        "https://twitter.com/login",
        "https://pbs.twimg.com/media/a.jpg",
        "https://X.COM./explore",
    ])
    func allowedHostsLoad(_ address: String) {
        #expect(main(address) == .allow)
    }

    @Test("Shared sign-in providers open inside the space")
    func sharedSignInHosts() {
        #expect(main("https://accounts.google.com/o/oauth2/auth") == .allow)
        #expect(main("https://appleid.apple.com/auth/authorize") == .allow)
    }

    @Test("Other websites ask before leaving the space")
    func externalOriginsAsk() {
        let address = "https://news.example.org/story"
        #expect(main(address, tap: true) == .askToLeave(url(address), .otherWebsite))
        // A redirect to another site asks too.
        #expect(main(address) == .askToLeave(url(address), .otherWebsite))
        // Look-alike hosts are not subdomains.
        #expect(main("https://evilx.com/") == .askToLeave(url("https://evilx.com/"), .otherWebsite))
        #expect(main("https://x.com.evil.example/") == .askToLeave(url("https://x.com.evil.example/"), .otherWebsite))
    }

    @Test("Plain http pages never load in a space")
    func httpsIsEnforced() {
        #expect(main("http://x.com/") == .askToLeave(url("http://x.com/"), .insecure))
        #expect(frame("http://ads.example.com/frame") == .block(.insecure))
        #expect(window("http://example.com/") == .askToLeave(url("http://example.com/"), .insecure))
    }

    @Test("Private and local network addresses are refused", arguments: [
        "https://localhost/", "https://192.168.1.1/", "https://10.0.0.8/admin", "http://127.0.0.1:8080/", "https://router.local/",
    ])
    func localNetworkBlocked(_ address: String) {
        #expect(main(address) == .block(.localNetwork))
        #expect(frame(address) == .block(.localNetwork))
    }

    @Test("Embedded HTTPS frames belong to the page")
    func subframes() {
        #expect(frame("https://www.youtube.com/embed/abc") == .allow)
        #expect(frame("https://challenges.cloudflare.com/turnstile") == .allow)
        #expect(frame("about:blank") == .allow)
        #expect(frame("blob:https://x.com/1234") == .allow)
    }

    @Test("Popups: in-space and sign-in windows open inside the space; others ask")
    func popups() {
        // Script-opened sign-in windows start empty.
        #expect(window(nil) == .openPopup)
        #expect(window("about:blank") == .openPopup)
        #expect(window("https://x.com/i/oauth2/authorize") == .openPopup)
        #expect(window("https://accounts.google.com/signin") == .openPopup)
        #expect(window("https://example.com/article") == .askToLeave(url("https://example.com/article"), .otherWebsite))
    }

    @Test("data:, blob:, file: and javascript: never become pages")
    func unsafeSchemes() {
        #expect(main("data:text/html,hi") == .block(.unsupportedScheme))
        #expect(main("blob:https://x.com/1") == .block(.unsupportedScheme))
        #expect(main("file:///etc/hosts") == .block(.unsupportedScheme))
        #expect(main("javascript:alert(1)") == .block(.unsupportedScheme))
        #expect(window("data:text/html,hi") == .block(.unsupportedScheme))
        #expect(main("about:config") == .block(.unsupportedScheme))
        #expect(policy.decide(WebSpaceNavigationRequest(url: nil, target: .mainFrame)) == .block(.missingURL))
    }

    @Test("App links and mailto ask only after a tap; scripts and frames cannot open them")
    func otherApps() {
        #expect(main("mailto:someone@example.com", tap: true) == .askToLeave(url("mailto:someone@example.com"), .otherApp))
        #expect(main("twitter://timeline") == .block(.unsupportedScheme))
        #expect(frame("instagram://user?username=a") == .block(.unsupportedScheme))
    }

    @Test("Downloads are refused and offered to the browser")
    func downloads() {
        let file = url("https://x.com/archive.zip")
        #expect(policy.decide(WebSpaceNavigationRequest(url: file, target: .mainFrame, isUserAction: true, isDownload: true))
            == .askToLeave(file, .download))
        #expect(policy.decide(WebSpaceNavigationRequest(url: file, target: .subframe, isDownload: true)) == .block(.unsupportedScheme))
        #expect(policy.decideResponse(url: file, isMainFrame: true, canShowMIMEType: false, isAttachment: false) == .askToLeave(file, .download))
        #expect(policy.decideResponse(url: file, isMainFrame: true, canShowMIMEType: true, isAttachment: true) == .askToLeave(file, .download))
        #expect(policy.decideResponse(url: file, isMainFrame: false, canShowMIMEType: false, isAttachment: false) == .block(.unsupportedScheme))
        #expect(policy.decideResponse(url: url("https://x.com/home"), isMainFrame: true, canShowMIMEType: true, isAttachment: false) == .allow)
    }

    @Test("A host the user allowed opens in place afterwards")
    func allowedLater() {
        var space = xSpace
        space.allowedHosts.append("example.org")
        let updated = WebSpaceNavigationPolicy(space: space)
        #expect(updated.decide(WebSpaceNavigationRequest(url: url("https://www.example.org/"), target: .mainFrame)) == .allow)
    }
}
