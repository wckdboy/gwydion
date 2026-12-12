import Foundation
import GwydionCore

/// What the browser is asked to do: the facts of a WebKit navigation, without WebKit types, so the policy is
/// testable on its own.
public struct WebSpaceNavigationRequest: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        /// The page itself (top-level navigation, including server redirects).
        case mainFrame
        /// An embedded frame inside the page.
        case subframe
        /// A new window: `target=_blank`, `window.open` or a sign-in popup.
        case newWindow
    }

    public var url: URL?
    public var target: Target
    /// The user tapped a link or submitted a form (rather than a script or redirect starting the navigation).
    public var isUserAction: Bool
    /// WebKit flagged the navigation as a download (`download` attribute).
    public var isDownload: Bool
    /// The frame that asked for a new window (`newWindow` only; WebKit's `sourceFrame`).
    public var opener: Opener

    /// Who opened a new window. A blank window shows whatever its opener writes into it, with no address of its
    /// own, so only the page itself or a frame from one of the space's hosts may open one.
    public enum Opener: Equatable, Sendable {
        /// The page itself (the main frame of the space's web view or of its popup).
        case mainFrame
        /// An embedded frame, with the host of its security origin (empty when it has none, such as a sandboxed
        /// or `data:` frame).
        case subframe(host: String)
    }

    public init(url: URL?, target: Target, isUserAction: Bool = false, isDownload: Bool = false, opener: Opener = .mainFrame) {
        self.url = url
        self.target = target
        self.isUserAction = isUserAction
        self.isDownload = isDownload
        self.opener = opener
    }
}

public enum WebSpaceNavigationDecision: Equatable, Sendable {
    /// Load it here.
    case allow
    /// Open a new in-space window (sign-in popups need one, with the same data store, to report back).
    case openPopup
    /// The address is outside the space: ask, then open it in Safari (or in the app that owns the link).
    case askToLeave(URL, LeaveReason)
    /// Refused without asking.
    case block(BlockReason)
}

public enum LeaveReason: Equatable, Sendable {
    /// An HTTPS website that is not one of the space's hosts.
    case otherWebsite
    /// A plain `http` address; spaces load only HTTPS.
    case insecure
    /// `mailto:`, `tel:`, an app link and other non-web addresses.
    case otherApp
    /// A file download; spaces do not save files.
    case download
}

public enum BlockReason: Equatable, Sendable {
    /// The address itself names the local network: a private, loopback or link-local IP literal, or a local name
    /// such as `localhost` or `*.local` (`URLValidator.isLocalOrPrivateHost`).
    ///
    /// This is a check on the address only, for navigations only. A public-looking hostname that resolves to a
    /// private address, and `fetch`, XHR, WebSocket and other subresource requests (which never reach the navigation
    /// delegate), are not caught here. iOS's Local Network permission is the backstop (ADR-0006).
    case localAddress
    /// Insecure content inside an HTTPS page.
    case insecure
    /// `data:`, `blob:`, `file:` and `javascript:` pages, and app links a script opened without a tap.
    case unsupportedScheme
    case missingURL
    /// A blank window (no address, or `about:blank`) asked for by an embedded frame that is not from one of the
    /// space's hosts: it could fill the window with content of its own while the origin bar shows no address.
    case untrustedOpener
}

/// Navigation rules for a web space (ADR-0006): HTTPS only, top-level pages stay on the space's hosts, everything
/// else leaves the space only after the user agrees.
public struct WebSpaceNavigationPolicy: Sendable {
    public let space: WebSpace

    public init(space: WebSpace) {
        self.space = space
    }

    public func decide(_ request: WebSpaceNavigationRequest) -> WebSpaceNavigationDecision {
        guard let url = request.url, let scheme = url.scheme?.lowercased() else {
            // A script-opened popup starts empty and is pointed at its sign-in page afterwards.
            return request.target == .newWindow ? blankPopup(openedBy: request.opener) : .block(.missingURL)
        }
        switch scheme {
        case "https":
            guard let host = url.host(percentEncoded: false), !host.isEmpty else { return .block(.missingURL) }
            if URLValidator.isLocalOrPrivateHost(host) { return .block(.localAddress) }
            if request.isDownload { return request.target == .subframe ? .block(.unsupportedScheme) : .askToLeave(url, .download) }
            switch request.target {
            case .subframe:
                // Embedded frames (players, captchas, sign-in widgets) belong to the page the user chose to load.
                return .allow
            case .mainFrame:
                return space.allows(host: host) ? .allow : .askToLeave(url, .otherWebsite)
            case .newWindow:
                return space.allows(host: host) ? .openPopup : .askToLeave(url, .otherWebsite)
            }
        case "about":
            // `about:blank` and `about:srcdoc`: empty documents pages and popups start from.
            let path = url.absoluteString.lowercased()
            guard path == "about:blank" || path == "about:srcdoc" else { return .block(.unsupportedScheme) }
            return request.target == .newWindow ? blankPopup(openedBy: request.opener) : .allow
        case "http":
            // No host (`http://`, `http:///path`): nothing to offer Safari either.
            guard let host = url.host(percentEncoded: false), !host.isEmpty else { return .block(.missingURL) }
            if URLValidator.isLocalOrPrivateHost(host) { return .block(.localAddress) }
            return request.target == .subframe ? .block(.insecure) : .askToLeave(url, .insecure)
        case "data", "blob":
            // Page-generated content inside a frame is part of the page; never as a whole page or window.
            return request.target == .subframe ? .allow : .block(.unsupportedScheme)
        case "file", "javascript", "ftp":
            return .block(.unsupportedScheme)
        case "ws", "wss":
            // WebSocket connections are subresources and never reach the navigation delegate, so this only
            // refuses a link or window pointed at a WebSocket address (instead of offering it to another app).
            // It does not filter the page's WebSockets (see `BlockReason.localAddress`).
            return .block(.unsupportedScheme)
        default:
            // mailto:, tel:, app links. Only on a tap: sites also try to open their app from scripts and hidden
            // frames, and a space must not be pushed out of.
            guard request.target != .subframe, request.isUserAction else { return .block(.unsupportedScheme) }
            return .askToLeave(url, .otherApp)
        }
    }

    /// A blank window shows only what its opener writes into it. The page itself may open one (sign-in popups
    /// start this way); an embedded frame only when it comes from one of the space's hosts.
    private func blankPopup(openedBy opener: WebSpaceNavigationRequest.Opener) -> WebSpaceNavigationDecision {
        switch opener {
        case .mainFrame:
            return .openPopup
        case let .subframe(host):
            return space.allows(host: host) ? .openPopup : .block(.untrustedOpener)
        }
    }

    /// A response the page cannot show, or one marked as an attachment, is a download: refused, with an offer to
    /// open it in Safari when it is the page itself.
    public func decideResponse(url: URL?, isMainFrame: Bool, canShowMIMEType: Bool, isAttachment: Bool) -> WebSpaceNavigationDecision {
        guard !canShowMIMEType || isAttachment else { return .allow }
        guard isMainFrame, let url, url.scheme?.lowercased() == "https" else { return .block(.unsupportedScheme) }
        return .askToLeave(url, .download)
    }
}

/// Which failed loads are worth an error screen. Loads that were cancelled, or that the space refused on purpose
/// (a navigation or response policy said no, or a download was refused), are not failures.
public enum WebSpaceLoadErrorFilter {
    /// WebKit's legacy error domain (`WebKitErrorDomain`), where policy-related load errors are reported.
    public static let webKitLegacyDomain = "WebKitErrorDomain"

    public static func shouldShow(domain: String, code: Int) -> Bool {
        switch domain {
        case NSURLErrorDomain:
            // NSURLErrorCancelled: a new navigation replaced this one, the user stopped it, or a policy cancelled it.
            return code != NSURLErrorCancelled
        case webKitLegacyDomain:
            // 100 cannot show content type, 101 cannot show URL, 102 frame load interrupted by policy change
            // (every navigation or response this space cancels), 204 plug-in (media) will handle the load.
            return ![100, 101, 102, 204].contains(code)
        default:
            return true
        }
    }

    public static func shouldShow(_ error: any Error) -> Bool {
        let nsError = error as NSError
        return shouldShow(domain: nsError.domain, code: nsError.code)
    }
}

/// What a popup's origin bar shows. A popup with no address of its own (nil or `about:blank`, filled in by its
/// opener) is never shown as secure, and the opener's host is always named, so a window cannot pose as another site.
public struct WebSpacePopupOrigin: Equatable, Sendable {
    /// The popup's own host, or `nil` when it has no web address.
    public var host: String?
    /// A lock is shown only for an HTTPS page whose every resource was loaded securely.
    public var isSecure: Bool
    /// Host of the page that opened the popup ("Opened by x.com"), when known.
    public var openerHost: String?

    public init(url: URL?, hasOnlySecureContent: Bool, openerHost: String?) {
        let scheme = url?.scheme?.lowercased()
        let host = url?.host(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 }
        self.host = scheme == "https" || scheme == "http" ? host : nil
        isSecure = scheme == "https" && self.host != nil && hasOnlySecureContent
        self.openerHost = openerHost.flatMap { $0.isEmpty ? nil : $0 }
    }
}
