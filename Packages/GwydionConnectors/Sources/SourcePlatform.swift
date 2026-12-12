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
    case gotosocial
    case wordpress
    case blogger
    case ghost
    case bearBlog
    case microBlog
    case writeAs
    case gitlab
    case arxiv
    case pypi
    case itchIO
    /// Services whose robots.txt asks automated clients not to fetch their feeds: offered only when the
    /// user turns them on (owner decision 2026-12-12, issue #36; see `robotsOptIn`).
    case flickr
    case lobsters
    case stackExchange
    case wikipedia
    case codeberg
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
        case .gotosocial: return String(localized: "GoToSocial", bundle: .module)
        case .wordpress: return String(localized: "WordPress", bundle: .module)
        case .blogger: return String(localized: "Blogger", bundle: .module)
        case .ghost: return String(localized: "Ghost", bundle: .module)
        case .bearBlog: return String(localized: "Bear Blog", bundle: .module)
        case .microBlog: return String(localized: "Micro.blog", bundle: .module)
        case .writeAs: return String(localized: "Write.as", bundle: .module)
        case .gitlab: return String(localized: "GitLab", bundle: .module)
        case .arxiv: return String(localized: "arXiv", bundle: .module)
        case .pypi: return String(localized: "PyPI", bundle: .module)
        case .itchIO: return String(localized: "itch.io", bundle: .module)
        case .flickr: return String(localized: "Flickr", bundle: .module)
        case .lobsters: return String(localized: "Lobsters", bundle: .module)
        case .stackExchange: return String(localized: "Stack Exchange", bundle: .module)
        case .wikipedia: return String(localized: "Wikipedia & Wikimedia", bundle: .module)
        case .codeberg: return String(localized: "Codeberg", bundle: .module)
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
        case .gotosocial:
            return String(localized: "Paste a profile link or a handle, such as @name@gts.example. The account must have its RSS feed turned on.", bundle: .module)
        case .wordpress:
            return String(localized: "Paste a WordPress.com site address, such as name.wordpress.com. Self-hosted WordPress sites work as websites.", bundle: .module)
        case .blogger:
            return String(localized: "Paste a blog address, such as name.blogspot.com, or a label link.", bundle: .module)
        case .ghost:
            return String(localized: "Paste a Ghost(Pro) site address, such as name.ghost.io, or a tag or author link. Ghost sites on their own domain work as websites.", bundle: .module)
        case .bearBlog:
            return String(localized: "Paste a blog address, such as name.bearblog.dev.", bundle: .module)
        case .microBlog:
            return String(localized: "Paste a blog address, such as name.micro.blog, or a category link.", bundle: .module)
        case .writeAs:
            return String(localized: "Paste a blog link, such as write.as/name, or a hashtag link. WriteFreely blogs on their own domain work as websites.", bundle: .module)
        case .gitlab:
            return String(localized: "Paste a project link for its releases, or a user or group link for public activity.", bundle: .module)
        case .arxiv:
            return String(localized: "Paste a category listing, such as arxiv.org/list/cs.AI/new, or a category feed.", bundle: .module)
        case .pypi:
            return String(localized: "Paste a project link, such as pypi.org/project/name, to follow its releases.", bundle: .module)
        case .itchIO:
            return String(localized: "Paste a browse page, such as itch.io/games/new-and-popular, or itch.io for the latest games.", bundle: .module)
        case .flickr:
            return String(localized: "Paste a Flickr profile, group or tag page. Gwydion uses the feed the page links to.", bundle: .module)
        case .lobsters:
            return String(localized: "Paste lobste.rs for the front page, or a tag page such as lobste.rs/t/swift.", bundle: .module)
        case .stackExchange:
            return String(localized: "Paste a question, tag or site page from Stack Overflow or another Stack Exchange site.", bundle: .module)
        case .wikipedia:
            return String(localized: "Paste a Wikipedia language site, such as en.wikipedia.org, for the feeds its main page offers.", bundle: .module)
        case .codeberg:
            return String(localized: "Paste a repository or user link, such as codeberg.org/name/project.", bundle: .module)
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
        // Without trailing root dots: `music.youtube.com.` names the same host as `music.youtube.com`.
        guard let host = feedURL.host.map(DomainMatching.normalized) else { return .web }
        let bare = ProviderRecognizer.strippedHost(host)
        let path = feedURL.path

        if bare == "youtube.com" || bare == "youtu.be" || host.hasSuffix(".youtube.com") { return .youtube }
        if bare == "reddit.com" || host.hasSuffix(".reddit.com") || bare == "redd.it" || host.hasSuffix(".redd.it") { return .reddit }
        if host.hasSuffix(".tumblr.com") || bare == "tumblr.com" { return .tumblr }
        if bare == "medium.com" || host.hasSuffix(".medium.com") { return .medium }
        if host.hasSuffix(".substack.com") || bare == "substack.com" { return .substack }
        if bare == "github.com" { return .github }
        if host == "news.ycombinator.com" { return .hackerNews }
        if bare == "bsky.app" { return .bluesky }
        if host.hasSuffix(".wordpress.com") || bare == "wordpress.com" { return .wordpress }
        if host.hasSuffix(".blogspot.com") || bare == "blogger.com" { return .blogger }
        if host.hasSuffix(".ghost.io") { return .ghost }
        if host.hasSuffix(".bearblog.dev") { return .bearBlog }
        if host.hasSuffix(".micro.blog") || bare == "micro.blog" { return .microBlog }
        if bare == "write.as" { return .writeAs }
        if bare == "gitlab.com" { return .gitlab }
        if bare == "arxiv.org" || host.hasSuffix(".arxiv.org") { return .arxiv }
        if bare == "pypi.org" { return .pypi }
        if bare == "itch.io" || host.hasSuffix(".itch.io") { return .itchIO }
        if let optIn = robotsOptInPlatform(host: host) { return optIn }

        // Host-agnostic paths of self-hosted software (documented feed paths, ADR-0004).
        if path.hasPrefix("/feeds/c/") || path.hasPrefix("/feeds/u/") { return .lemmy }
        if path.hasPrefix("/feeds/videos.") || path.hasPrefix("/feeds/podcast/videos.") { return .peertube }
        // Mastodon profile feeds (`/@name.rss`), as advertised by Mastodon profile pages.
        let segments = path.split(separator: "/")
        if segments.count == 1, segments[0].hasPrefix("@"), segments[0].hasSuffix(".rss") { return .mastodon }
        // GoToSocial profile feeds (`/@name/feed.rss`), as documented by GoToSocial.
        if segments.count == 2, segments[0].hasPrefix("@"), segments[1] == "feed.rss" { return .gotosocial }
        return .web
    }

    /// Services that document or offer public feeds but whose robots.txt asks all automated clients not to
    /// fetch those feed addresses (checked 2026-12-12, ADR-0004). The owner decided each user chooses (issue #36):
    /// they are off until turned on in Settings, and while off they are never fetched.
    public static let robotsOptIn: [SourcePlatform] = [.flickr, .lobsters, .stackExchange, .wikipedia, .codeberg]

    /// True for the services in `robotsOptIn`.
    public var asksNotToBeFetched: Bool { Self.robotsOptIn.contains(self) }

    /// The domains a `robotsOptIn` service serves pages and feeds from; the domain itself and every subdomain
    /// belong to it. Separate CDN domains (for example images embedded in other feeds) are not included.
    public var robotsDomains: [String] {
        switch self {
        case .flickr: ["flickr.com", "flic.kr"]
        case .lobsters: ["lobste.rs"]
        case .stackExchange: ["stackoverflow.com", "stackexchange.com", "superuser.com", "serverfault.com", "askubuntu.com", "mathoverflow.net", "stackapps.com"]
        // Wikipedia and its Wikimedia sister projects share the same robots.txt rule and FeaturedFeeds feeds.
        case .wikipedia: ["wikipedia.org", "wiktionary.org", "wikinews.org", "wikiquote.org", "wikisource.org", "wikibooks.org",
                          "wikiversity.org", "wikivoyage.org", "wikidata.org", "wikimedia.org", "mediawiki.org"]
        case .codeberg: ["codeberg.org"]
        default: []
        }
    }

    /// Image hosts inside a `robotsDomains` domain that are not part of the service's switch.
    static let robotsImageHosts: Set<String> = ["upload.wikimedia.org"]

    /// The `robotsOptIn` service `host` belongs to, if any (the domain itself or any subdomain).
    public static func robotsOptInPlatform(host: String) -> SourcePlatform? {
        var value = host.lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        // Wikimedia's image host serves files embedded in other feeds; like other image hosts it follows the
        // "Load images" setting instead of a service switch.
        guard !robotsImageHosts.contains(value) else { return nil }
        return robotsOptIn.first { platform in
            DomainMatching.host(value, isWithinAnyOf: platform.robotsDomains)
        }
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
