import Foundation
import GwydionCore

public struct DiscoveredFeed: Sendable, Equatable, Hashable {
    public let url: URL
    public let title: String?
    public let provider: SourceProvider

    public init(url: URL, title: String?, provider: SourceProvider) {
        self.url = url
        self.title = title
        self.provider = provider
    }
}

/// Discovers syndication feeds from standard HTML `<link rel="alternate">` elements.
/// Never contacts any third-party discovery service.
public enum FeedDiscovery {
    private static let supportedMIMEs: [String: SourceProvider] = [
        "application/rss+xml": .rss,
        "application/atom+xml": .atom,
        "application/feed+json": .jsonFeed,
        "application/json": .jsonFeed,
    ]

    public static func discover(
        inHTML html: String,
        baseURL: URL,
        policy: URLSafetyPolicy = .default
    ) -> [DiscoveredFeed] {
        guard let linkRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var discovered: [DiscoveredFeed] = []
        var seen: Set<String> = []

        for match in linkRegex.matches(in: html, options: [], range: range) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let attrs = parseAttributes(in: tag)

            guard let rel = attrs["rel"]?.lowercased(),
                  rel.split(whereSeparator: { $0.isWhitespace }).contains("alternate"),
                  let rawType = attrs["type"]?.lowercased().split(separator: ";").first.map(String.init),
                  let provider = supportedMIMEs[rawType.trimmingCharacters(in: .whitespaces)],
                  // Attribute values are HTML-escaped (`&amp;` in query strings, as on Wikipedia's main page).
                  let href = attrs["href"].map(HTMLSanitizer.decodeHTMLEntities),
                  let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL,
                  let validated = try? URLValidator.validateFetchURL(resolved, policy: policy)
            else { continue }

            let canonical = URLValidator.canonicalize(validated)
            if seen.insert(canonical.absoluteString).inserted {
                let title = attrs["title"].map(HTMLSanitizer.decodeHTMLEntities)
                discovered.append(DiscoveredFeed(url: canonical, title: title, provider: provider))
            }
        }
        return discovered
    }

    private static func parseAttributes(in tag: String) -> [String: String] {
        guard let attrRegex = try? NSRegularExpression(
            pattern: #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#,
            options: []
        ) else {
            return [:]
        }
        var result: [String: String] = [:]
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        for match in attrRegex.matches(in: tag, options: [], range: range) {
            guard let keyRange = Range(match.range(at: 1), in: tag) else { continue }
            let key = String(tag[keyRange]).lowercased()
            let valRange = Range(match.range(at: 2), in: tag)
                ?? Range(match.range(at: 3), in: tag)
                ?? Range(match.range(at: 4), in: tag)
            if let valRange {
                result[key] = String(tag[valRange])
            }
        }
        return result
    }
}
