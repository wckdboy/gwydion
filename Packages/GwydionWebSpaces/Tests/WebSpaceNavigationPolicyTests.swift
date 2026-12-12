import Foundation
import Testing
@testable import GwydionWebSpaces

// Issue #43 / ADR-0006: navigation rules for a web space. Pure logic; no web view, no network.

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

    @Test("Private and local addresses (IP literals, local names) are refused", arguments: [
        "https://localhost/", "https://192.168.1.1/", "https://10.0.0.8/admin", "http://127.0.0.1:8080/", "https://router.local/",
    ])
    func localAddressesBlocked(_ address: String) {
        #expect(main(address) == .block(.localAddress))
        #expect(frame(address) == .block(.localAddress))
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

    @Test("Blank popups: only the page itself or a frame from the space's hosts may open one")
    func blankPopupOpeners() {
        func blank(_ address: String?, _ opener: WebSpaceNavigationRequest.Opener) -> WebSpaceNavigationDecision {
            policy.decide(WebSpaceNavigationRequest(url: address.map(url), target: .newWindow, opener: opener))
        }
        for address in [nil, "about:blank"] {
            #expect(blank(address, .mainFrame) == .openPopup)
            #expect(blank(address, .subframe(host: "x.com")) == .openPopup)
            #expect(blank(address, .subframe(host: "platform.twitter.com")) == .openPopup)
            #expect(blank(address, .subframe(host: "accounts.google.com")) == .openPopup)
            // A third-party ad or embed frame cannot open a window it fills itself, with no address to show.
            #expect(blank(address, .subframe(host: "ads.example.net")) == .block(.untrustedOpener))
            #expect(blank(address, .subframe(host: "")) == .block(.untrustedOpener))
        }
        // A real address is judged on its own host, whoever opens it.
        #expect(blank("https://x.com/i/flow/login", .subframe(host: "ads.example.net")) == .openPopup)
        #expect(blank("https://ads.example.net/landing", .subframe(host: "ads.example.net"))
            == .askToLeave(url("https://ads.example.net/landing"), .otherWebsite))
    }

    @Test("WebSocket addresses never navigate; they are not offered to another app either")
    func webSocketLinks() {
        #expect(main("wss://x.com/socket", tap: true) == .block(.unsupportedScheme))
        #expect(window("ws://x.com/socket") == .block(.unsupportedScheme))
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

@Suite("Web space load errors")
struct WebSpaceLoadErrorFilterTests {
    @Test("Cancelled and policy-refused loads show no error screen", arguments: [
        (NSURLErrorDomain, NSURLErrorCancelled),
        ("WebKitErrorDomain", 100),
        ("WebKitErrorDomain", 101),
        ("WebKitErrorDomain", 102),
        ("WebKitErrorDomain", 204),
    ])
    func ignored(_ domain: String, _ code: Int) {
        #expect(!WebSpaceLoadErrorFilter.shouldShow(domain: domain, code: code))
        #expect(!WebSpaceLoadErrorFilter.shouldShow(NSError(domain: domain, code: code)))
    }

    @Test("Real failures show the error screen", arguments: [
        (NSURLErrorDomain, NSURLErrorNotConnectedToInternet),
        (NSURLErrorDomain, NSURLErrorTimedOut),
        (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
        ("WebKitErrorDomain", 103),
        ("WKErrorDomain", 102),
    ])
    func shown(_ domain: String, _ code: Int) {
        #expect(WebSpaceLoadErrorFilter.shouldShow(domain: domain, code: code))
    }
}

@Suite("Web space popup origin")
struct WebSpacePopupOriginTests {
    @Test("A popup with no web address is never shown as secure, and names its opener")
    func blankIsNotSecure() {
        for address in [nil, "about:blank", "about:srcdoc"] {
            let origin = WebSpacePopupOrigin(url: address.map(url), hasOnlySecureContent: true, openerHost: "x.com")
            #expect(origin.host == nil)
            #expect(!origin.isSecure)
            #expect(origin.openerHost == "x.com")
        }
    }

    @Test("An HTTPS popup shows its host and a lock only when all content is secure")
    func httpsPopup() {
        let page = url("https://accounts.google.com/signin")
        let secure = WebSpacePopupOrigin(url: page, hasOnlySecureContent: true, openerHost: "x.com")
        #expect(secure.host == "accounts.google.com" && secure.isSecure)
        #expect(!WebSpacePopupOrigin(url: page, hasOnlySecureContent: false, openerHost: nil).isSecure)
        let insecure = WebSpacePopupOrigin(url: url("http://example.com/"), hasOnlySecureContent: true, openerHost: "")
        #expect(insecure.host == "example.com" && !insecure.isSecure)
        #expect(insecure.openerHost == nil)
        #expect(WebSpacePopupOrigin(url: url("data:text/html,hi"), hasOnlySecureContent: true, openerHost: nil).host == nil)
    }
}
