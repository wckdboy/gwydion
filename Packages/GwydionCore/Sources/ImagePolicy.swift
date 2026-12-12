import Foundation

/// Decides which image references from untrusted feed content may become displayable image
/// attachments (issue #16). Anything rejected here is never stored as an image and never fetched.
///
/// Rejected: non-`https` URLs (including `data:` and `http:`), URLs with embedded credentials or
/// without a host, images declared at 3 px or less in either dimension, and well-known tracking
/// pixel/beacon endpoints. The list is deliberately conservative: a false positive hides one image,
/// a false negative leaks a read receipt.
public enum ImageReferencePolicy {
    /// Declared width or height at or below this is treated as a tracking pixel or spacer.
    public static let maxPixelDimension = 3

    /// Hosts (or parent domains) whose images are tracking beacons.
    static let trackingHosts: [String] = [
        "pixel.wp.com",
        "stats.wordpress.com",
        "doubleclick.net",
        "google-analytics.com",
        "googletagmanager.com",
        "pixel.quantserve.com",
        "scorecardresearch.com",
        "pixel.facebook.com",
        "ct.pinterest.com",
        "bat.bing.com",
        "analytics.twitter.com",
    ]

    /// File names (without extension) that are only ever used for beacons and spacers.
    static let trackingFileStems: Set<String> = ["pixel", "1x1", "spacer", "beacon"]
    /// Names that are beacons only as tiny GIF/PNG files (`/open.gif`, `blank.gif`).
    static let trackingGIFStems: Set<String> = ["open", "blank", "clear", "transparent", "trans"]

    /// The validated URL when the reference is displayable, otherwise `nil`.
    public static func displayableURL(_ url: URL?, width: Int? = nil, height: Int? = nil) -> URL? {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil
        else { return nil }
        if let width, width <= maxPixelDimension { return nil }
        if let height, height <= maxPixelDimension { return nil }
        if isTrackingURL(url) { return nil }
        return url
    }

    /// Well-known tracking pixel and beacon URL patterns.
    public static func isTrackingURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()

        if trackingHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        // Mailchimp open tracking: *.list-manage.com/track/...
        if host == "list-manage.com" || host.hasSuffix(".list-manage.com"), path.hasPrefix("/track") { return true }
        // Facebook pixel endpoint.
        if host.hasSuffix("facebook.com"), path == "/tr" || path.hasPrefix("/tr/") { return true }
        // FeedBurner click/flare trackers: feeds.feedburner.com/~r/... and /~ff/...
        if host.contains("feedburner"), path.contains("/~r/") || path.contains("/~ff/") || path.hasPrefix("/~r") || path.hasPrefix("/~ff") {
            return true
        }

        let segments = path.split(separator: "/").map(String.init)
        if path.contains("1x1") { return true }
        if segments.contains("pixel") || segments.contains("tracking") || segments.contains("beacon") { return true }
        if let last = segments.last {
            let parts = last.split(separator: ".", maxSplits: 1).map(String.init)
            let stem = parts.first ?? last
            let ext = parts.count > 1 ? parts[1] : ""
            if trackingFileStems.contains(stem) { return true }
            if trackingGIFStems.contains(stem), ["gif", "png", ""].contains(ext) { return true }
        }
        return false
    }
}

/// An `<img>` reference found in item HTML, before any URL resolution.
public struct HTMLImageReference: Sendable, Equatable, Hashable {
    /// The raw `src` (or lazy-load `data-src`, or first `srcset` candidate), entity-decoded.
    public let source: String
    public let altText: String?
    public let width: Int?
    public let height: Int?

    public init(source: String, altText: String?, width: Int?, height: Int?) {
        self.source = source
        self.altText = altText
        self.width = width
        self.height = height
    }

    /// Resolves the reference against `base` and applies `ImageReferencePolicy`.
    public func displayableURL(relativeTo base: URL?) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("data:") else { return nil }
        let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
        return ImageReferencePolicy.displayableURL(resolved, width: width, height: height)
    }
}
