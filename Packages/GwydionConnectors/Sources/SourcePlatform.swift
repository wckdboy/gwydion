import Foundation
import GwydionCore

/// The platform a source comes from, for display only (badges, "how to add" hints). Derived from the
/// stored feed URL and provider, so it needs no schema change (ADR-0004). `rawValue` is a stable
/// identifier the UI may map to its own symbols and colours; this layer carries neither.
public enum SourcePlatform: String, Sendable, Codable, CaseIterable, Hashable {
    /// Any website, blog or podcast feed (RSS 2.0, Atom 1.0, JSON Feed) with no more specific platform.
    case web
    case youtube
    case lemmy
    case peertube
    case tumblr
    case medium
    case substack
    case github
    case hackerNews
    case bluesky
    case mastodon
    /// Only recognised so existing sources can be labelled; Reddit ended RSS support (ADR-0004).
    case reddit

    public var displayName: String {
        switch self {
        case .web: return String(localized: "Website", bundle: .module)
        case .youtube: return String(localized: "YouTube", bundle: .module)
        case .lemmy: return String(localized: "Lemmy", bundle: .module)
        case .peertube: return String(localized: "PeerTube", bundle: .module)
        case .tumblr: return String(localized: "Tumblr", bundle: .module)
        case .medium: return String(localized: "Medium", bundle: .module)
        case .substack: return String(localized: "Substack", bundle: .module)
        case .github: return String(localized: "GitHub", bundle: .module)
        case .hackerNews: return String(localized: "Hacker News", bundle: .module)
        case .bluesky: return String(localized: "Bluesky", bundle: .module)
        case .mastodon: return String(localized: "Mastodon", bundle: .module)
        case .reddit: return String(localized: "Reddit", bundle: .module)
        }
    }

    /// One sentence telling the user what to paste.
    public var addHint: String {
        switch self {
        case .web:
            return String(localized: "Paste the address of a website, blog, podcast or feed.", bundle: .module)
        case .youtube:
            return String(localized: "Paste a channel link, such as youtube.com/@name.", bundle: .module)
        case .lemmy:
            return String(localized: "Paste a community link, such as lemmy.world/c/name, or !name@lemmy.world.", bundle: .module)
        case .peertube:
            return String(localized: "Paste a channel or account link from a PeerTube server.", bundle: .module)
        case .tumblr:
            return String(localized: "Paste a blog address, such as name.tumblr.com.", bundle: .module)
        case .medium:
            return String(localized: "Paste a profile, publication or tag link, such as medium.com/@name.", bundle: .module)
        case .substack:
            return String(localized: "Paste a publication address, such as name.substack.com.", bundle: .module)
        case .github:
            return String(localized: "Paste a repository link for its releases and tags, or a profile link for public activity.", bundle: .module)
        case .hackerNews:
            return String(localized: "Paste news.ycombinator.com to follow the front page.", bundle: .module)
        case .bluesky:
            return String(localized: "Paste a profile link or a handle, such as @name.bsky.social. Sign in to read your home timeline instead.", bundle: .module)
        case .mastodon:
            return String(localized: "Paste a profile link or a handle, such as @name@mastodon.social. Sign in to read your home timeline instead.", bundle: .module)
        case .reddit:
            return String(localized: "Reddit no longer offers RSS feeds, so Reddit cannot be added.", bundle: .module)
        }
    }

    /// Maps a source's feed URL (and provider) to its platform. Pure; never touches the network.
    public static func identify(feedURL: URL, provider: SourceProvider) -> SourcePlatform {
        switch provider {
        case .mastodon: return .mastodon
        case .bluesky: return .bluesky
        case .rss, .atom, .jsonFeed, .demo: break
        }
        guard let host = feedURL.host?.lowercased() else { return .web }
        let bare = ProviderRecognizer.strippedHost(host)
        let path = feedURL.path

        if bare == "youtube.com" || bare == "youtu.be" || host.hasSuffix(".youtube.com") { return .youtube }
        if bare == "reddit.com" || host.hasSuffix(".reddit.com") || bare == "redd.it" { return .reddit }
        if host.hasSuffix(".tumblr.com") || bare == "tumblr.com" { return .tumblr }
        if bare == "medium.com" || host.hasSuffix(".medium.com") { return .medium }
        if host.hasSuffix(".substack.com") || bare == "substack.com" { return .substack }
        if bare == "github.com" { return .github }
        if host == "news.ycombinator.com" { return .hackerNews }
        if bare == "bsky.app" { return .bluesky }

        // Host-agnostic paths of self-hosted software (documented feed paths, ADR-0004).
        if path.hasPrefix("/feeds/c/") || path.hasPrefix("/feeds/u/") { return .lemmy }
        if path.hasPrefix("/feeds/videos.") || path.hasPrefix("/feeds/podcast/videos.") { return .peertube }
        // Mastodon profile feeds (`/@name.rss`), as advertised by Mastodon profile pages.
        let segments = path.split(separator: "/")
        if segments.count == 1, segments[0].hasPrefix("@"), segments[0].hasSuffix(".rss") { return .mastodon }
        return .web
    }
}

extension Source {
    /// Display platform of this source (ADR-0004).
    public var platform: SourcePlatform {
        SourcePlatform.identify(feedURL: feedURL, provider: provider)
    }
}

extension DiscoveredFeed {
    /// Display platform of a discovered feed, e.g. to badge resolver results before subscribing.
    public var platform: SourcePlatform {
        SourcePlatform.identify(feedURL: url, provider: provider)
    }
}
