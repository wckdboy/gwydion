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

    public init(url: URL?, target: Target, isUserAction: Bool = false, isDownload: Bool = false) {
        self.url = url
        self.target = target
        self.isUserAction = isUserAction
        self.isDownload = isDownload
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
    /// A private, loopback or local-network address (a web page must not reach the user's network).
    case localNetwork
    /// Insecure content inside an HTTPS page.
    case insecure
    /// `data:`, `blob:`, `file:` and `javascript:` pages, and app links a script opened without a tap.
    case unsupportedScheme
    case missingURL
}

/// Navigation rules for a web space (ADR-0005): HTTPS only, top-level pages stay on the space's hosts, everything
/// else leaves the space only after the user agrees.
public struct WebSpaceNavigationPolicy: Sendable {
    public let space: WebSpace

    public init(space: WebSpace) {
        self.space = space
    }

    public func decide(_ request: WebSpaceNavigationRequest) -> WebSpaceNavigationDecision {
        guard let url = request.url, let scheme = url.scheme?.lowercased() else {
            // A script-opened popup starts empty and is pointed at its sign-in page afterwards.
            return request.target == .newWindow ? .openPopup : .block(.missingURL)
        }
        switch scheme {
        case "https":
            guard let host = url.host(percentEncoded: false), !host.isEmpty else { return .block(.missingURL) }
            if URLValidator.isLocalOrPrivateHost(host) { return .block(.localNetwork) }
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
            return request.target == .newWindow ? .openPopup : .allow
        case "http":
            if let host = url.host(percentEncoded: false), URLValidator.isLocalOrPrivateHost(host) {
                return .block(.localNetwork)
            }
            return request.target == .subframe ? .block(.insecure) : .askToLeave(url, .insecure)
        case "data", "blob":
            // Page-generated content inside a frame is part of the page; never as a whole page or window.
            return request.target == .subframe ? .allow : .block(.unsupportedScheme)
        case "file", "javascript", "ws", "wss", "ftp":
            return .block(.unsupportedScheme)
        default:
            // mailto:, tel:, app links. Only on a tap: sites also try to open their app from scripts and hidden
            // frames, and a space must not be pushed out of.
            guard request.target != .subframe, request.isUserAction else { return .block(.unsupportedScheme) }
            return .askToLeave(url, .otherApp)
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
