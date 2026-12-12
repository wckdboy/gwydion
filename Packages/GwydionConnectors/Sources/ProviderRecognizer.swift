import Foundation
import GwydionCore

/// One step of resolving user input to a feed. Every URL in a step has passed `URLValidator`.
public enum ResolutionStep: Sendable, Equatable, Hashable {
    /// A feed at a URL pattern the platform documents. Used as is; no fetch is needed.
    case feed(URL, format: SourceProvider)
    /// A documented feed path on a server whose software is not yet known (e.g. Lemmy or PeerTube
    /// at `/c/<name>`). Accepted only if the response parses as a feed.
    case probe(URL, platform: SourcePlatform)
    /// A page that advertises its feeds with standard `<link rel="alternate">` autodiscovery.
    case discoverPage(URL)
    /// Any address: the URL itself if it is a feed, otherwise the feeds its page advertises.
    case fetchOrDiscover(URL)
}

/// What the input looks like and how to resolve it, most specific step first. The resolver returns
/// the feeds of the first step that yields any.
public struct ProviderPlan: Sendable, Equatable {
    public let platform: SourcePlatform
    public let steps: [ResolutionStep]

    public init(platform: SourcePlatform, steps: [ResolutionStep]) {
        self.platform = platform
        self.steps = steps
    }
}

public enum ProviderRecognition: Sendable, Equatable {
    case plan(ProviderPlan)
    /// A recognised platform or page that offers no public feed Gwydion may read. `name` is the
    /// platform name and `reason` a localized sentence for the user.
    case unsupported(name: String, reason: String)
    /// Not an address, handle or community name.
    case invalid(reason: String)
}

/// Offline, pure recognition of user input (URL, `@user@server`, `@handle.bsky.social`,
/// `!community@instance`, `r/name`). Never touches the network (ADR-0004).
public enum ProviderRecognizer {
    static let lemmySort = "Hot"

    public static func recognize(_ rawInput: String, policy: URLSafetyPolicy = .default) -> ProviderRecognition {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !input.contains(where: { $0.isWhitespace }) else { return invalid() }

        if let reddit = redditShorthand(input) { return reddit }
        if !input.contains("://") {
            if input.hasPrefix("!") { return lemmyCommunityHandle(input, policy: policy) }
            if input.hasPrefix("did:") { return blueskyDID(input, policy: policy) }
            let ats = input.filter { $0 == "@" }.count
            if ats == 2, input.hasPrefix("@") { return fediverseHandle(String(input.dropFirst()), policy: policy) }
            if ats == 1, input.hasPrefix("@") { return blueskyHandle(input, policy: policy) }
            if ats == 1, !input.hasPrefix("@"), !input.contains("/") {
                return fediverseHandle(input, policy: policy)
            }
            if ats == 0, !input.contains("/"), input.lowercased().hasSuffix(".bsky.social") {
                return blueskyHandle(input, policy: policy)
            }
            if ats > 0, !input.contains("/") { return invalid() }
        }

        var text = input
        if !text.contains("://") { text = "https://" + text }
        // Without trailing root dots, so `music.youtube.com.` is recognised as YouTube (issue #52).
        guard let parsed = URL(string: text), let host = parsed.host.map(DomainMatching.normalized), host.contains(".") || host.contains(":")
        else { return invalid() }
        let url: URL
        do {
            url = try URLValidator.validateFetchURL(parsed, policy: policy)
        } catch let GwydionError.unsafeURL(reason) {
            return .invalid(reason: reason)
        } catch {
            return invalid()
        }
        return recognize(url: url, host: host, policy: policy)
    }

    // MARK: URLs

    private static func recognize(url: URL, host: String, policy: URLSafetyPolicy) -> ProviderRecognition {
        let bare = strippedHost(host)
        let segments = url.path.split(separator: "/").map(String.init)
        let generic = ProviderPlan(platform: .web, steps: [.fetchOrDiscover(url)])

        if let closed = closedPlatform(bare) {
            return .unsupported(
                name: closed,
                reason: String(localized: "\(closed) does not offer a public feed. Closed platforms cannot be added as sources.", bundle: .module)
            )
        }
        if bare == "reddit.com" || host.hasSuffix(".reddit.com") || bare == "redd.it" || host.hasSuffix(".redd.it") { return redditUnsupported() }
        if host == "podcasts.apple.com" || host == "itunes.apple.com" {
            return .unsupported(
                name: "Apple Podcasts",
                reason: String(localized: "Apple does not document how to find a show’s RSS feed from an Apple Podcasts link. Paste the show’s RSS feed address instead.", bundle: .module)
            )
        }
        if let excluded = ProviderCatalog.excludedHost(host: host, bare: bare) {
            return .unsupported(name: excluded.name, reason: excluded.reason)
        }
        if let optIn = SourcePlatform.robotsOptInPlatform(host: host) {
            return robotsOptIn(optIn, host: host, segments: segments, url: url, policy: policy)
        }
        if bare == "youtube.com" || bare == "youtu.be" || host.hasSuffix(".youtube.com") {
            return youtube(url: url, bare: bare, segments: segments)
        }
        if host.hasSuffix(".tumblr.com") || bare == "tumblr.com" {
            return tumblr(host: host, bare: bare, segments: segments, url: url, policy: policy)
        }
        if bare == "medium.com" || host.hasSuffix(".medium.com") {
            return medium(host: host, bare: bare, segments: segments, url: url, policy: policy)
        }
        if host.hasSuffix(".substack.com") {
            if segments.first == "feed" { return .plan(ProviderPlan(platform: .substack, steps: [.fetchOrDiscover(url)])) }
            guard let feed = make("https://\(host)/feed", policy) else { return invalid() }
            return .plan(ProviderPlan(platform: .substack, steps: [.feed(feed, format: .rss)]))
        }
        if bare == "github.com" { return github(segments: segments, url: url, policy: policy) }
        if host == "news.ycombinator.com" {
            if segments == ["rss"] { return .plan(ProviderPlan(platform: .hackerNews, steps: [.fetchOrDiscover(url)])) }
            guard let home = make("https://news.ycombinator.com/", policy) else { return invalid() }
            return .plan(ProviderPlan(platform: .hackerNews, steps: [.discoverPage(home)]))
        }
        if bare == "bsky.app" { return bluesky(segments: segments, url: url, policy: policy) }
        if isBlogHost(host, of: "wordpress.com"), !reservedWordPressHosts.contains(host) {
            return wordpress(host: host, segments: segments, url: url, policy: policy)
        }
        if isBlogHost(host, of: "blogspot.com") { return blogger(host: host, segments: segments, url: url, policy: policy) }
        if isBlogHost(host, of: "ghost.io") { return ghost(host: host, segments: segments, url: url, policy: policy) }
        if isBlogHost(host, of: "bearblog.dev") {
            return bearBlog(host: host, segments: segments, url: url, policy: policy)
        }
        if isBlogHost(host, of: "micro.blog"), !reservedMicroBlogHosts.contains(host) {
            return microBlog(host: host, segments: segments, url: url, policy: policy)
        }
        if bare == "micro.blog" { return microBlogProfile(segments: segments, url: url, policy: policy) }
        if bare == "write.as" { return writeAs(segments: segments, url: url, policy: policy) }
        if bare == "gitlab.com" { return gitlab(segments: segments, url: url, policy: policy) }
        if bare == "arxiv.org" || bare == "export.arxiv.org" || host == "rss.arxiv.org" {
            return arxiv(host: host, segments: segments, url: url, policy: policy)
        }
        if bare == "pypi.org" { return pypi(segments: segments, url: url, policy: policy) }
        if bare == "itch.io" { return itch(segments: segments, url: url, policy: policy) }
        if let selfHosted = selfHosted(host: host, port: url.port, segments: segments, url: url, policy: policy) {
            return selfHosted
        }
        return .plan(generic)
    }

    /// Services whose robots.txt asks automated clients not to fetch their feeds (issue #36). Recognised so the
    /// app can label them and refuse them while the user has them off; nothing is constructed. The pasted address
    /// is used if it is a feed, otherwise the feeds its page advertises. A Wikipedia language site resolves through
    /// its main page, which carries the featured feeds (Extension:FeaturedFeeds); `/w/…` feed addresses are used as is.
    private static func robotsOptIn(
        _ platform: SourcePlatform,
        host: String,
        segments: [String],
        url: URL,
        policy: URLSafetyPolicy
    ) -> ProviderRecognition {
        // A pasted feed address (`?feed=` / `&feed=`, e.g. Special:RecentChanges?feed=atom) is used as is.
        let isFeedQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "feed" } ?? false
        if platform == .wikipedia, segments.first != "w", !isFeedQuery {
            var site = host
            while site.hasSuffix(".") { site.removeLast() }
            site = site.replacingOccurrences(of: ".m.wikipedia.org", with: ".wikipedia.org")
            let suffix = ".wikipedia.org"
            if site.hasSuffix(suffix) {
                let language = String(site.dropLast(suffix.count))
                if isDNSLabel(language), !["www", "m"].contains(language), let main = make("https://\(site)/", policy) {
                    return .plan(ProviderPlan(platform: .wikipedia, steps: [.discoverPage(main)]))
                }
            }
        }
        return .plan(ProviderPlan(platform: platform, steps: [.fetchOrDiscover(url)]))
    }

    private static func youtube(url: URL, bare: String, segments: [String]) -> ProviderRecognition {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if query.contains(where: { $0.name == "playlist_id" }) || segments.first == "playlist" || (segments.first == "watch" && query.contains { $0.name == "list" }) {
            return .unsupported(
                name: "YouTube",
                reason: String(localized: "YouTube documents feeds for channels only, not playlists. Paste the channel link instead.", bundle: .module)
            )
        }
        if let channelID = query.first(where: { $0.name == "channel_id" })?.value, let feed = youtubeChannelFeed(channelID) {
            return .plan(ProviderPlan(platform: .youtube, steps: [.feed(feed, format: .atom)]))
        }
        if segments.count >= 2, segments[0] == "channel", let feed = youtubeChannelFeed(segments[1]) {
            return .plan(ProviderPlan(platform: .youtube, steps: [.feed(feed, format: .atom)]))
        }
        if bare != "youtu.be", let first = segments.first {
            let path: String?
            if first.hasPrefix("@"), first.count > 1 {
                path = first
            } else if (first == "c" || first == "user"), segments.count >= 2 {
                path = "\(first)/\(segments[1])"
            } else {
                path = nil
            }
            if let path, let page = make("https://www.youtube.com/\(path)", .default) {
                return .plan(ProviderPlan(platform: .youtube, steps: [.discoverPage(page)]))
            }
        }
        return .unsupported(
            name: "YouTube",
            reason: String(localized: "Paste a YouTube channel link, such as youtube.com/@name. Videos and playlists have no feed of their own.", bundle: .module)
        )
    }

    private static func tumblr(host: String, bare: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if host.hasSuffix(".tumblr.com"), bare != "tumblr.com" {
            if segments.first == "rss" { return .plan(ProviderPlan(platform: .tumblr, steps: [.fetchOrDiscover(url)])) }
            guard let page = make("https://\(host)/", policy) else { return invalid() }
            return .plan(ProviderPlan(platform: .tumblr, steps: [.discoverPage(page)]))
        }
        // tumblr.com/<blog>: the blog's own address is <blog>.tumblr.com.
        if let blog = segments.first, isDNSLabel(blog), !reservedTumblrPaths.contains(blog),
           let page = make("https://\(blog.lowercased()).tumblr.com/", policy)
        {
            return .plan(ProviderPlan(platform: .tumblr, steps: [.discoverPage(page)]))
        }
        return .unsupported(
            name: "Tumblr",
            reason: String(localized: "Paste a Tumblr blog address, such as name.tumblr.com.", bundle: .module)
        )
    }

    private static func medium(host: String, bare: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        func feed(_ path: String, on feedHost: String = "medium.com") -> ProviderRecognition {
            guard let feedURL = make("https://\(feedHost)/\(path)", policy) else { return invalid() }
            return .plan(ProviderPlan(platform: .medium, steps: [.feed(feedURL, format: .rss)]))
        }
        if bare != "medium.com" {
            // <user>.medium.com: documented feed at <user>.medium.com/feed.
            return segments.first == "feed" ? .plan(ProviderPlan(platform: .medium, steps: [.fetchOrDiscover(url)])) : feed("feed", on: host)
        }
        guard let first = segments.first else {
            return .unsupported(name: "Medium", reason: SourcePlatform.medium.addHint)
        }
        if first == "feed" { return .plan(ProviderPlan(platform: .medium, steps: [.fetchOrDiscover(url)])) }
        if first.hasPrefix("@"), first.count > 1 { return feed("feed/\(first)") }
        if first == "tag", segments.count >= 2 { return feed("feed/tag/\(segments[1])") }
        if reservedMediumPaths.contains(first) {
            return .unsupported(name: "Medium", reason: SourcePlatform.medium.addHint)
        }
        if segments.count >= 3, segments[1] == "tagged" { return feed("feed/\(first)/tagged/\(segments[2])") }
        return feed("feed/\(first)")
    }

    private static func github(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        guard let owner = segments.first, isGitHubName(owner), !reservedGitHubPaths.contains(owner.lowercased()) else {
            if segments.last?.hasSuffix(".atom") == true {
                return .plan(ProviderPlan(platform: .github, steps: [.fetchOrDiscover(url)]))
            }
            return .unsupported(name: "GitHub", reason: SourcePlatform.github.addHint)
        }
        if segments.last?.hasSuffix(".atom") == true {
            return .plan(ProviderPlan(platform: .github, steps: [.fetchOrDiscover(url)]))
        }
        if segments.count >= 2 {
            var repo = segments[1]
            if repo.hasSuffix(".git") { repo.removeLast(4) }
            guard isGitHubName(repo), let releases = make("https://github.com/\(owner)/\(repo)/releases", policy) else {
                return .unsupported(name: "GitHub", reason: SourcePlatform.github.addHint)
            }
            // The releases page advertises its release and tag Atom feeds.
            return .plan(ProviderPlan(platform: .github, steps: [.discoverPage(releases)]))
        }
        // Documented user timeline: GET /feeds `user_url` template, served as Atom.
        guard let timeline = make("https://github.com/\(owner)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .github, steps: [.feed(timeline, format: .atom)]))
    }

    private static func bluesky(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        guard segments.count >= 2, segments[0] == "profile" else {
            return .unsupported(name: "Bluesky", reason: SourcePlatform.bluesky.addHint)
        }
        let actor = segments[1]
        if segments.count >= 3, segments[2] == "feed" || segments[2] == "lists" {
            return .unsupported(
                name: "Bluesky",
                reason: String(localized: "Bluesky offers public feeds for profiles only, not for custom feeds or lists.", bundle: .module)
            )
        }
        if segments.count == 3, segments[2] == "rss" {
            return .plan(ProviderPlan(platform: .bluesky, steps: [.fetchOrDiscover(url)]))
        }
        guard actor.hasPrefix("did:") ? AtprotoIdentityResolver.isValidDID(actor) : (try? AtprotoIdentityResolver.normalizeHandle(actor)) != nil,
              let page = make("https://bsky.app/profile/\(actor.hasPrefix("did:") ? actor : actor.lowercased())", policy)
        else {
            return .unsupported(name: "Bluesky", reason: SourcePlatform.bluesky.addHint)
        }
        return .plan(ProviderPlan(platform: .bluesky, steps: [.discoverPage(page)]))
    }

    /// Paths of self-hosted software on any host: Mastodon-style profiles, Lemmy and PeerTube.
    private static func selfHosted(host: String, port: Int?, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition? {
        let origin = port.map { "https://\(host):\($0)" } ?? "https://\(host)"
        guard let first = segments.first else { return nil }

        if first.hasPrefix("@"), first.count > 1, segments.count == 2, segments[1] == "feed.rss" {
            // GoToSocial's documented profile feed.
            return .plan(ProviderPlan(platform: .gotosocial, steps: [.fetchOrDiscover(url)]))
        }
        if first.hasPrefix("@"), first.count > 1, segments.count <= 2, !first.hasSuffix(".rss") {
            guard let page = make("\(origin)/\(first)", policy) else { return nil }
            var steps: [ResolutionStep] = [.discoverPage(page)]
            if let gotosocial = make("\(origin)/\(first)/feed.rss", policy) { steps.append(.probe(gotosocial, platform: .gotosocial)) }
            return .plan(ProviderPlan(platform: .mastodon, steps: steps + [.fetchOrDiscover(url)]))
        }
        guard segments.count >= 2 else { return nil }
        let name = segments[1]
        // `name@remote` is a federated copy; its documented feed lives on its home server.
        let (localName, home) = splitRemote(name, defaultOrigin: origin)
        guard isCommunityName(localName) else { return nil }

        var steps: [ResolutionStep] = []
        switch first {
        case "c":
            if let lemmy = lemmyFeed(origin: home, kind: "c", name: localName, policy: policy) { steps.append(.probe(lemmy, platform: .lemmy)) }
            if let peertube = peertubeFeed(origin: home, parameter: "videoChannelName", value: localName, policy: policy) {
                steps.append(.probe(peertube, platform: .peertube))
            }
        case "u":
            if let lemmy = lemmyFeed(origin: home, kind: "u", name: localName, policy: policy) { steps.append(.probe(lemmy, platform: .lemmy)) }
        case "video-channels":
            if let peertube = peertubeFeed(origin: home, parameter: "videoChannelName", value: localName, policy: policy) {
                steps.append(.probe(peertube, platform: .peertube))
            }
        case "a", "accounts":
            if let peertube = peertubeFeed(origin: home, parameter: "accountName", value: localName, policy: policy) {
                steps.append(.probe(peertube, platform: .peertube))
            }
        default:
            return nil
        }
        guard !steps.isEmpty else { return nil }
        let platform: SourcePlatform = first == "u" ? .lemmy : (first == "c" ? .web : .peertube)
        return .plan(ProviderPlan(platform: platform, steps: steps + [.fetchOrDiscover(url)]))
    }

    // MARK: Blogs (documented feed URLs, ADR-0004)

    /// WordPress.com: "add /feed/ to the end of your website's URL"; category, tag and author archives
    /// have their own documented `/feed/`.
    /// A hosted blog address: exactly one label before `domain` (`name.wordpress.com`), so media and service hosts
    /// such as `name.files.wordpress.com` are not mistaken for blogs.
    static func isBlogHost(_ host: String, of domain: String) -> Bool {
        guard host.hasSuffix("." + domain) else { return false }
        let label = host.dropLast(domain.count + 1)
        return !label.isEmpty && !label.contains(".")
    }

    private static func wordpress(host: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.last == "feed" || segments.first == "feed" {
            return .plan(ProviderPlan(platform: .wordpress, steps: [.fetchOrDiscover(url)]))
        }
        var path = "feed/"
        if segments.count >= 2, ["category", "tag", "author"].contains(segments[0]), let name = pathComponent(segments[1]) {
            path = "\(segments[0])/\(name)/feed/"
        }
        guard let feed = make("https://\(host)/\(path)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .wordpress, steps: [.feed(feed, format: .rss)]))
    }

    /// Blogger: posts feed `/feeds/posts/default` (Atom) and label feeds `/feeds/posts/default/-/<label>`.
    private static func blogger(host: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.first == "feeds" { return .plan(ProviderPlan(platform: .blogger, steps: [.fetchOrDiscover(url)])) }
        var path = "feeds/posts/default"
        if segments.count >= 3, segments[0] == "search", segments[1] == "label", let label = pathComponent(segments[2]) {
            path += "/-/\(label)"
        }
        guard let feed = make("https://\(host)/\(path)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .blogger, steps: [.feed(feed, format: .atom)]))
    }

    /// Ghost(Pro) sites: "adding /rss/ to most URLs … produces an automatically generated rss feed"
    /// (main index, author and tag archives).
    private static func ghost(host: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.last == "rss" { return .plan(ProviderPlan(platform: .ghost, steps: [.fetchOrDiscover(url)])) }
        var path = "rss/"
        if segments.count >= 2, ["tag", "author"].contains(segments[0]), let name = pathComponent(segments[1]) {
            path = "\(segments[0])/\(name)/rss/"
        }
        guard let feed = make("https://\(host)/\(path)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .ghost, steps: [.feed(feed, format: .rss)]))
    }

    /// Bear Blog: Atom feed at `/feed/`; tag feeds with `?q=<tag>` (the blog's tag pages are `/blog/?q=<tag>`).
    private static func bearBlog(host: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.first == "feed" { return .plan(ProviderPlan(platform: .bearBlog, steps: [.fetchOrDiscover(url)])) }
        guard var components = URLComponents(string: "https://\(host)/feed/") else { return invalid() }
        if segments == ["blog"], let tag = queryValue(url, "q"), !tag.isEmpty {
            components.queryItems = [URLQueryItem(name: "q", value: tag)]
        }
        guard let feed = components.url.flatMap({ try? URLValidator.validateFetchURL($0, policy: policy) }) else { return invalid() }
        return .plan(ProviderPlan(platform: .bearBlog, steps: [.feed(feed, format: .atom)]))
    }

    /// Micro.blog-hosted blogs: `/feed.xml`, and `/categories/<name>/feed.xml`.
    private static func microBlog(host: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if let last = segments.last, last.hasSuffix(".xml") || last.hasSuffix(".json") {
            return .plan(ProviderPlan(platform: .microBlog, steps: [.fetchOrDiscover(url)]))
        }
        var path = "feed.xml"
        if segments.count >= 2, segments[0] == "categories", let name = pathComponent(segments[1]) {
            path = "categories/\(name)/feed.xml"
        }
        guard let feed = make("https://\(host)/\(path)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .microBlog, steps: [.feed(feed, format: .rss)]))
    }

    /// `micro.blog/<user>`: a blog's address need not match the username, so the profile page's own
    /// advertised feed is used rather than a constructed one.
    private static func microBlogProfile(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.first == "feeds" { return .plan(ProviderPlan(platform: .microBlog, steps: [.fetchOrDiscover(url)])) }
        guard segments.count == 1, isCommunityName(segments[0]), !reservedMicroBlogPaths.contains(segments[0].lowercased()),
              let page = make("https://micro.blog/\(segments[0])", policy)
        else {
            return .unsupported(name: "Micro.blog", reason: SourcePlatform.microBlog.addHint)
        }
        return .plan(ProviderPlan(platform: .microBlog, steps: [.discoverPage(page)]))
    }

    /// Write.as (WriteFreely): "add /feed/ to the end of the blog's URL"; hashtag pages (`/tag:<name>`) too.
    private static func writeAs(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        guard let blog = segments.first, isCommunityName(blog), !reservedWriteAsPaths.contains(blog.lowercased()) else {
            return .unsupported(name: "Write.as", reason: SourcePlatform.writeAs.addHint)
        }
        if segments.last == "feed" { return .plan(ProviderPlan(platform: .writeAs, steps: [.fetchOrDiscover(url)])) }
        var path = "\(blog)/feed/"
        if segments.count >= 2, segments[1].hasPrefix("tag:"), let tag = pathComponent(String(segments[1].dropFirst(4))) {
            path = "\(blog)/tag:\(tag)/feed/"
        }
        guard let feed = make("https://write.as/\(path)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .writeAs, steps: [.feed(feed, format: .rss)]))
    }

    // MARK: Code, research and packages

    /// GitLab documents release, project, user and group activity feeds but not their URLs, so they come
    /// from each page's own `<link rel="alternate">`: a project's releases page, a user's or group's page.
    private static func gitlab(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.last?.hasSuffix(".atom") == true {
            return .plan(ProviderPlan(platform: .gitlab, steps: [.fetchOrDiscover(url)]))
        }
        // Nested groups are allowed; GitLab's own routes start at the `-` segment.
        let path = Array(segments.prefix { $0 != "-" })
        guard let first = path.first, !reservedGitLabPaths.contains(first.lowercased()),
              path.allSatisfy(isGitHubName), path.count <= 20
        else {
            return .unsupported(name: "GitLab", reason: SourcePlatform.gitlab.addHint)
        }
        var joined = path.joined(separator: "/")
        if path.count >= 2 {
            if joined.hasSuffix(".git") { joined.removeLast(4) }
            guard let releases = make("https://gitlab.com/\(joined)/-/releases", policy) else { return invalid() }
            return .plan(ProviderPlan(platform: .gitlab, steps: [.discoverPage(releases)]))
        }
        guard let page = make("https://gitlab.com/\(joined)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .gitlab, steps: [.discoverPage(page)]))
    }

    /// arXiv: "appending the category name to https://rss.arxiv.org/rss/", subject classes after a period,
    /// several categories joined with `+`.
    private static func arxiv(host: String, segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if host == "rss.arxiv.org" {
            guard segments.count == 2, segments[0] == "rss" || segments[0] == "atom", isArxivCategoryList(segments[1]) else {
                return .unsupported(name: "arXiv", reason: SourcePlatform.arxiv.addHint)
            }
            return .plan(ProviderPlan(platform: .arxiv, steps: [.fetchOrDiscover(url)]))
        }
        guard segments.count >= 2, segments[0] == "list" || segments[0] == "archive", isArxivCategoryList(segments[1]),
              let feed = make("https://rss.arxiv.org/rss/\(segments[1])", policy)
        else {
            return .unsupported(name: "arXiv", reason: SourcePlatform.arxiv.addHint)
        }
        return .plan(ProviderPlan(platform: .arxiv, steps: [.feed(feed, format: .rss)]))
    }

    /// PyPI: Project Releases Feed `https://pypi.org/rss/project/<project_name>/releases.xml`.
    private static func pypi(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.first == "rss" { return .plan(ProviderPlan(platform: .pypi, steps: [.fetchOrDiscover(url)])) }
        guard segments.count >= 2, segments[0] == "project", isPackageName(segments[1]),
              let feed = make("https://pypi.org/rss/project/\(segments[1])/releases.xml", policy)
        else {
            return .unsupported(name: "PyPI", reason: SourcePlatform.pypi.addHint)
        }
        return .plan(ProviderPlan(platform: .pypi, steps: [.feed(feed, format: .rss)]))
    }

    /// itch.io: "For any browse page URL … append .xml"; the home page maps to "Latest games uploaded".
    private static func itch(segments: [String], url: URL, policy: URLSafetyPolicy) -> ProviderRecognition {
        if segments.first == "feed" || segments.last?.hasSuffix(".xml") == true {
            return .plan(ProviderPlan(platform: .itchIO, steps: [.fetchOrDiscover(url)]))
        }
        guard let first = segments.first else {
            guard let latest = make("https://itch.io/feed/new.xml", policy) else { return invalid() }
            return .plan(ProviderPlan(platform: .itchIO, steps: [.feed(latest, format: .rss)]))
        }
        let encoded = segments.compactMap(pathComponent)
        guard itchBrowseSections.contains(first), encoded.count == segments.count,
              let feed = make("https://itch.io/\(encoded.joined(separator: "/")).xml", policy)
        else {
            return .unsupported(name: "itch.io", reason: SourcePlatform.itchIO.addHint)
        }
        return .plan(ProviderPlan(platform: .itchIO, steps: [.feed(feed, format: .rss)]))
    }

    // MARK: Handles

    private static func fediverseHandle(_ handle: String, policy: URLSafetyPolicy) -> ProviderRecognition {
        let parts = handle.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isCommunityName(parts[0]), let server = hostOnly(parts[1]),
              let page = make("https://\(server)/@\(parts[0])", policy)
        else { return invalid() }
        // Mastodon profile pages advertise their feed; GoToSocial documents `/@name/feed.rss` when the owner
        // turns RSS on. Both are servers of the same handle form, so the documented path is probed second.
        var steps: [ResolutionStep] = [.discoverPage(page)]
        if let gotosocial = make("https://\(server)/@\(parts[0])/feed.rss", policy) { steps.append(.probe(gotosocial, platform: .gotosocial)) }
        return .plan(ProviderPlan(platform: .mastodon, steps: steps))
    }

    private static func blueskyHandle(_ input: String, policy: URLSafetyPolicy) -> ProviderRecognition {
        guard let handle = try? AtprotoIdentityResolver.normalizeHandle(input),
              let page = make("https://bsky.app/profile/\(handle)", policy)
        else { return invalid() }
        return .plan(ProviderPlan(platform: .bluesky, steps: [.discoverPage(page)]))
    }

    private static func blueskyDID(_ input: String, policy: URLSafetyPolicy) -> ProviderRecognition {
        guard AtprotoIdentityResolver.isValidDID(input), let page = make("https://bsky.app/profile/\(input)", policy) else { return invalid() }
        return .plan(ProviderPlan(platform: .bluesky, steps: [.discoverPage(page)]))
    }

    private static func lemmyCommunityHandle(_ input: String, policy: URLSafetyPolicy) -> ProviderRecognition {
        let parts = input.dropFirst().split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isCommunityName(parts[0]), let server = hostOnly(parts[1]),
              let feed = lemmyFeed(origin: "https://\(server)", kind: "c", name: parts[0], policy: policy)
        else { return invalid() }
        return .plan(ProviderPlan(platform: .lemmy, steps: [.probe(feed, platform: .lemmy)]))
    }

    private static func redditShorthand(_ input: String) -> ProviderRecognition? {
        let lower = input.lowercased()
        let trimmed = lower.hasPrefix("/") ? String(lower.dropFirst()) : lower
        guard trimmed.hasPrefix("r/") || trimmed.hasPrefix("u/") else { return nil }
        let name = trimmed.dropFirst(2)
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "/") }) else { return nil }
        return redditUnsupported()
    }

    private static func redditUnsupported() -> ProviderRecognition {
        .unsupported(name: "Reddit", reason: SourcePlatform.reddit.addHint)
    }

    // MARK: Feed URL builders (documented patterns, ADR-0004)

    /// Documented YouTube channel feed (the push-notification topic URL).
    static func youtubeChannelFeed(_ channelID: String) -> URL? {
        guard channelID.count >= 10, channelID.count <= 64,
              channelID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return URL(string: "https://www.youtube.com/xml/feeds/videos.xml?channel_id=\(channelID)")
    }

    static func lemmyFeed(origin: String, kind: String, name: String, policy: URLSafetyPolicy) -> URL? {
        make("\(origin)/feeds/\(kind)/\(name).xml?sort=\(lemmySort)", policy)
    }

    static func peertubeFeed(origin: String, parameter: String, value: String, policy: URLSafetyPolicy) -> URL? {
        guard var components = URLComponents(string: "\(origin)/feeds/videos.xml") else { return nil }
        components.queryItems = [URLQueryItem(name: parameter, value: value)]
        return components.url.flatMap { try? URLValidator.validateFetchURL($0, policy: policy) }
    }

    /// Rewrites a discovered feed URL to its documented form: YouTube channel pages advertise
    /// `/feeds/videos.xml?channel_id=…`, which YouTube documents as `/xml/feeds/videos.xml?channel_id=…`.
    public static func documentedFeedURL(for url: URL) -> URL {
        guard let host = url.host?.lowercased(), strippedHost(host) == "youtube.com",
              url.path == "/feeds/videos.xml",
              let channelID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "channel_id" })?.value,
              let documented = youtubeChannelFeed(channelID)
        else { return url }
        return documented
    }

    // MARK: Helpers

    /// Host without the `www.`, `m.` or `mobile.` prefix, for matching.
    static func strippedHost(_ host: String) -> String {
        var value = host.lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        for prefix in ["www.", "m.", "mobile."] where value.hasPrefix(prefix) {
            return String(value.dropFirst(prefix.count))
        }
        return value
    }

    private static func make(_ string: String, _ policy: URLSafetyPolicy) -> URL? {
        URL(string: string).flatMap { try? URLValidator.validateFetchURL($0, policy: policy) }
    }

    private static func invalid() -> ProviderRecognition {
        .invalid(reason: String(localized: "Enter a web address, a handle such as @name@mastodon.social, or a community such as !name@lemmy.world.", bundle: .module))
    }

    private static func hostOnly(_ raw: String) -> String? {
        let host = raw.lowercased()
        guard host.contains("."), host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(isDNSLabel) else { return nil }
        return host
    }

    private static func splitRemote(_ name: String, defaultOrigin: String) -> (String, String) {
        let parts = name.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, let remote = hostOnly(parts[1]) { return (parts[0], "https://\(remote)") }
        return (name, defaultOrigin)
    }

    private static func isDNSLabel<S: StringProtocol>(_ label: S) -> Bool {
        !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
            && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Lemmy community, PeerTube channel and fediverse user names: letters, digits, `_`, `-`, `.`.
    private static func isCommunityName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") }
            && !name.hasPrefix(".")
    }

    private static func isGitHubName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
            && name != "." && name != ".."
    }

    /// One path segment, percent-encoded for reuse in a feed URL (labels and tags may contain spaces).
    private static func pathComponent(_ segment: String) -> String? {
        guard !segment.isEmpty, segment.count <= 200, segment != ".", segment != ".." else { return nil }
        return segment.addingPercentEncoding(withAllowedCharacters: unreservedCharacters)
    }

    private static let unreservedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func queryValue(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// arXiv categories (`cs`, `cs.AI`, `q-bio.NC`, `math-ph`), optionally joined with `+`.
    private static func isArxivCategoryList(_ value: String) -> Bool {
        let parts = value.split(separator: "+", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.count <= 20 && parts.allSatisfy { part in
            let pieces = part.split(separator: ".", omittingEmptySubsequences: false)
            return (1...2).contains(pieces.count) && pieces.allSatisfy { piece in
                !piece.isEmpty && piece.count <= 20 && piece.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "-") }
            }
        }
    }

    /// Python package names: letters, digits, `.`, `_`, `-`, starting and ending with a letter or digit.
    private static func isPackageName(_ name: String) -> Bool {
        guard let first = name.first, let last = name.last, name.count <= 200 else { return false }
        return first.isASCII && (first.isLetter || first.isNumber) && last.isASCII && (last.isLetter || last.isNumber)
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }
    }

    private static func closedPlatform(_ bare: String) -> String? {
        switch bare {
        case "x.com", "twitter.com": return "X"
        case "instagram.com": return "Instagram"
        case "facebook.com", "fb.com": return "Facebook"
        case "tiktok.com": return "TikTok"
        case "threads.net", "threads.com": return "Threads"
        case "linkedin.com": return "LinkedIn"
        default: return nil
        }
    }

    private static let reservedGitHubPaths: Set<String> = [
        "about", "collections", "enterprise", "events", "explore", "features", "login", "marketplace", "new",
        "notifications", "orgs", "pricing", "pulls", "issues", "search", "security-advisories", "settings",
        "sponsors", "topics", "trending", "codespaces", "copilot", "join", "signup", "site", "apps",
    ]
    private static let reservedMediumPaths: Set<String> = [
        "m", "me", "search", "plans", "about", "membership", "creators", "policy", "jobs-at-medium", "tag", "topics",
    ]
    /// WordPress.com's own service hosts, which are not user sites.
    private static let reservedWordPressHosts: Set<String> = [
        "en.wordpress.com", "public-api.wordpress.com", "developer.wordpress.com", "subscribe.wordpress.com",
        "dashboard.wordpress.com", "wordpress.com", "www.wordpress.com", "s0.wordpress.com", "s1.wordpress.com", "s2.wordpress.com",
    ]
    /// Micro.blog's own service hosts (the help centre is a forum, not a blog).
    private static let reservedMicroBlogHosts: Set<String> = ["help.micro.blog", "www.micro.blog", "api.micro.blog"]
    private static let reservedMicroBlogPaths: Set<String> = [
        "account", "about", "discover", "signin", "signup", "login", "new", "posts", "pricing", "books", "photos",
        "mentions", "replies", "bookmarks", "feeds", "search",
    ]
    private static let reservedWriteAsPaths: Set<String> = [
        "about", "api", "apps", "contact", "help", "login", "logout", "me", "new", "pad", "pricing", "privacy", "read",
        "signup", "terms",
    ]
    private static let reservedGitLabPaths: Set<String> = [
        "-", "admin", "api", "dashboard", "explore", "groups", "help", "projects", "public", "s", "search", "snippets",
        "users",
    ]
    /// itch.io browse sections (the site's own navigation); their pages take `.xml` for a feed.
    private static let itchBrowseSections: Set<String> = [
        "games", "tools", "game-assets", "comics", "books", "physical-games", "soundtracks", "game-mods", "misc",
    ]
    private static let reservedTumblrPaths: Set<String> = [
        "dashboard", "explore", "search", "tagged", "settings", "login", "register", "about", "help", "privacy", "policy",
    ]
}
