import Foundation
import Testing
import GwydionCore
@testable import GwydionConnectors

// Issue #18: offline recognition of provider input (ADR-0004). Synthetic names only.

private func steps(_ input: String) -> [ResolutionStep]? {
    if case let .plan(plan) = ProviderRecognizer.recognize(input) { return plan.steps }
    return nil
}

private func platform(_ input: String) -> SourcePlatform? {
    if case let .plan(plan) = ProviderRecognizer.recognize(input) { return plan.platform }
    return nil
}

private func url(_ string: String) -> URL { URL(string: string)! }

private func isUnsupported(_ input: String, name: String) -> Bool {
    if case let .unsupported(found, reason) = ProviderRecognizer.recognize(input) { return found == name && !reason.isEmpty }
    return false
}

private func isInvalid(_ input: String) -> Bool {
    if case .invalid = ProviderRecognizer.recognize(input) { return true }
    return false
}

@Suite("Provider recognition")
struct ProviderRecognitionTests {
    // MARK: YouTube

    @Test(arguments: [
        "https://www.youtube.com/channel/UCabcdefghijklmnopqrstuv",
        "youtube.com/channel/UCabcdefghijklmnopqrstuv/videos",
        "https://m.youtube.com/channel/UCabcdefghijklmnopqrstuv?si=tracking",
        "https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv",
    ])
    func youtubeChannelIDBuildsTheDocumentedFeed(input: String) {
        #expect(steps(input) == [.feed(url("https://www.youtube.com/xml/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv"), format: .atom)])
        #expect(platform(input) == .youtube)
    }

    @Test func youtubeHandlesAreDiscoveredFromTheChannelPage() {
        #expect(steps("https://m.youtube.com/@example/videos") == [.discoverPage(url("https://www.youtube.com/@example"))])
        #expect(steps("youtube.com/@example/") == [.discoverPage(url("https://www.youtube.com/@example"))])
        #expect(steps("https://www.youtube.com/c/Example") == [.discoverPage(url("https://www.youtube.com/c/Example"))])
        #expect(steps("https://www.youtube.com/user/example") == [.discoverPage(url("https://www.youtube.com/user/example"))])
    }

    @Test func youtubePlaylistsAndVideosAreUnsupported() {
        #expect(isUnsupported("https://www.youtube.com/playlist?list=PLabc", name: "YouTube"))
        #expect(isUnsupported("https://www.youtube.com/feeds/videos.xml?playlist_id=PLabc", name: "YouTube"))
        #expect(isUnsupported("https://www.youtube.com/watch?v=abc&list=PLabc", name: "YouTube"))
        #expect(isUnsupported("https://www.youtube.com/watch?v=abc", name: "YouTube"))
        #expect(isUnsupported("https://youtu.be/abc", name: "YouTube"))
    }

    @Test func youtubeDiscoveredFeedIsRewrittenToTheDocumentedForm() {
        let advertised = url("https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv")
        #expect(ProviderRecognizer.documentedFeedURL(for: advertised)
            == url("https://www.youtube.com/xml/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv"))
        let other = url("https://example.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv")
        #expect(ProviderRecognizer.documentedFeedURL(for: other) == other)
    }

    // MARK: Reddit, Apple Podcasts, closed platforms

    @Test(arguments: ["r/swift", "/r/swift", "u/someone", "https://www.reddit.com/r/swift/", "https://old.reddit.com/r/swift/.rss", "reddit.com/user/x", "https://redd.it/abc"])
    func redditIsUnsupported(input: String) {
        #expect(isUnsupported(input, name: "Reddit"))
    }

    @Test func applePodcastsIsUnsupported() {
        #expect(isUnsupported("https://podcasts.apple.com/dk/podcast/example/id123456789", name: "Apple Podcasts"))
    }

    @Test(arguments: [
        ("https://x.com/example", "X"), ("twitter.com/example", "X"), ("https://www.instagram.com/example/", "Instagram"),
        ("https://m.facebook.com/example", "Facebook"), ("https://www.tiktok.com/@example", "TikTok"),
        ("https://www.threads.net/@example", "Threads"), ("https://www.linkedin.com/in/example", "LinkedIn"),
    ])
    func closedPlatformsAreUnsupported(input: String, name: String) {
        #expect(isUnsupported(input, name: name))
    }

    // MARK: Medium, Substack, Tumblr

    @Test func mediumDocumentedFeeds() {
        #expect(steps("https://medium.com/@example") == [.feed(url("https://medium.com/feed/@example"), format: .rss)])
        #expect(steps("medium.com/@example/some-story-123abc?source=x") == [.feed(url("https://medium.com/feed/@example"), format: .rss)])
        #expect(steps("https://example.medium.com/") == [.feed(url("https://example.medium.com/feed"), format: .rss)])
        #expect(steps("https://medium.com/example-pub") == [.feed(url("https://medium.com/feed/example-pub"), format: .rss)])
        #expect(steps("https://medium.com/example-pub/tagged/swift") == [.feed(url("https://medium.com/feed/example-pub/tagged/swift"), format: .rss)])
        #expect(steps("https://medium.com/tag/swift") == [.feed(url("https://medium.com/feed/tag/swift"), format: .rss)])
        #expect(steps("https://medium.com/feed/@example") == [.fetchOrDiscover(url("https://medium.com/feed/@example"))])
        #expect(isUnsupported("https://medium.com/", name: "Medium"))
        #expect(isUnsupported("https://medium.com/search?q=x", name: "Medium"))
    }

    @Test func substackDocumentedFeed() {
        #expect(steps("example.substack.com") == [.feed(url("https://example.substack.com/feed"), format: .rss)])
        #expect(steps("https://example.substack.com/p/a-post?utm_source=x") == [.feed(url("https://example.substack.com/feed"), format: .rss)])
        #expect(platform("example.substack.com") == .substack)
    }

    @Test func tumblrBlogPagesAreDiscovered() {
        #expect(steps("example.tumblr.com") == [.discoverPage(url("https://example.tumblr.com/"))])
        #expect(steps("https://example.tumblr.com/post/123/title") == [.discoverPage(url("https://example.tumblr.com/"))])
        #expect(steps("https://www.tumblr.com/example") == [.discoverPage(url("https://example.tumblr.com/"))])
        #expect(steps("https://example.tumblr.com/rss") == [.fetchOrDiscover(url("https://example.tumblr.com/rss"))])
        #expect(isUnsupported("https://www.tumblr.com/dashboard", name: "Tumblr"))
    }

    // MARK: GitHub, Hacker News

    @Test func githubRepositoriesAndProfiles() {
        let releases = [ResolutionStep.discoverPage(url("https://github.com/example/project/releases"))]
        #expect(steps("https://github.com/example/project") == releases)
        #expect(steps("github.com/example/project/") == releases)
        #expect(steps("https://github.com/example/project.git") == releases)
        #expect(steps("https://www.github.com/example/project/issues?q=x") == releases)
        #expect(steps("https://github.com/example") == [.feed(url("https://github.com/example"), format: .atom)])
        #expect(steps("https://github.com/example/project/releases.atom") == [.fetchOrDiscover(url("https://github.com/example/project/releases.atom"))])
        #expect(isUnsupported("https://github.com/settings", name: "GitHub"))
        #expect(isUnsupported("https://github.com/", name: "GitHub"))
    }

    @Test func hackerNewsFrontPage() {
        #expect(steps("news.ycombinator.com") == [.discoverPage(url("https://news.ycombinator.com/"))])
        #expect(steps("https://news.ycombinator.com/item?id=1") == [.discoverPage(url("https://news.ycombinator.com/"))])
        #expect(steps("https://news.ycombinator.com/rss") == [.fetchOrDiscover(url("https://news.ycombinator.com/rss"))])
    }

    // MARK: Bluesky

    @Test func blueskyProfilesAndHandles() {
        let page = [ResolutionStep.discoverPage(url("https://bsky.app/profile/example.bsky.social"))]
        #expect(steps("@example.bsky.social") == page)
        #expect(steps("example.bsky.social") == page)
        #expect(steps("@Example.BSKY.social") == page)
        #expect(steps("https://bsky.app/profile/example.bsky.social") == page)
        #expect(steps("https://bsky.app/profile/example.bsky.social/post/3abc") == page)
        #expect(steps("@example.com") == [.discoverPage(url("https://bsky.app/profile/example.com"))])
        #expect(steps("did:plc:abcdefghijklmnopqrstuvwx") == [.discoverPage(url("https://bsky.app/profile/did:plc:abcdefghijklmnopqrstuvwx"))])
        #expect(steps("https://bsky.app/profile/did:plc:abcdefghijklmnopqrstuvwx/rss")
            == [.fetchOrDiscover(url("https://bsky.app/profile/did:plc:abcdefghijklmnopqrstuvwx/rss"))])
        #expect(isUnsupported("https://bsky.app/profile/example.bsky.social/feed/whats-hot", name: "Bluesky"))
        #expect(isUnsupported("https://bsky.app/profile/example.bsky.social/lists/abc", name: "Bluesky"))
        #expect(isUnsupported("https://bsky.app/", name: "Bluesky"))
    }

    // MARK: Fediverse, Lemmy, PeerTube

    @Test func mastodonHandlesAndProfiles() {
        // The profile page's advertised feed first, then GoToSocial's documented `/@name/feed.rss`.
        let page: [ResolutionStep] = [
            .discoverPage(url("https://mastodon.example/@alice")),
            .probe(url("https://mastodon.example/@alice/feed.rss"), platform: .gotosocial),
        ]
        #expect(steps("@alice@mastodon.example") == page)
        #expect(steps("alice@Mastodon.Example") == page)
        #expect(platform("@alice@mastodon.example") == .mastodon)
        #expect(steps("https://mastodon.example/@alice/") == page + [.fetchOrDiscover(url("https://mastodon.example/@alice/"))])
        #expect(steps("https://mastodon.example/@alice.rss") == [.fetchOrDiscover(url("https://mastodon.example/@alice.rss"))])
    }

    @Test func lemmyCommunities() {
        let feed = url("https://lemmy.example/feeds/c/swift.xml?sort=Hot")
        #expect(steps("!swift@lemmy.example") == [.probe(feed, platform: .lemmy)])
        #expect(platform("!swift@lemmy.example") == .lemmy)
        #expect(steps("https://lemmy.example/u/alice") == [
            .probe(url("https://lemmy.example/feeds/u/alice.xml?sort=Hot"), platform: .lemmy),
            .fetchOrDiscover(url("https://lemmy.example/u/alice")),
        ])
    }

    @Test func ambiguousChannelPathsProbeLemmyThenPeerTube() {
        #expect(steps("https://server.example/c/swift") == [
            .probe(url("https://server.example/feeds/c/swift.xml?sort=Hot"), platform: .lemmy),
            .probe(url("https://server.example/feeds/videos.xml?videoChannelName=swift"), platform: .peertube),
            .fetchOrDiscover(url("https://server.example/c/swift")),
        ])
        // A federated copy is read from its home server.
        #expect(steps("https://lemmy.example/c/swift@other.example")?.first
            == .probe(url("https://other.example/feeds/c/swift.xml?sort=Hot"), platform: .lemmy))
    }

    @Test func peertubeChannelsAndAccounts() {
        #expect(steps("https://tube.example/video-channels/my_channel/videos") == [
            .probe(url("https://tube.example/feeds/videos.xml?videoChannelName=my_channel"), platform: .peertube),
            .fetchOrDiscover(url("https://tube.example/video-channels/my_channel/videos")),
        ])
        #expect(steps("https://tube.example/a/alice")?.first
            == .probe(url("https://tube.example/feeds/videos.xml?accountName=alice"), platform: .peertube))
        #expect(steps("https://tube.example/accounts/alice")?.first
            == .probe(url("https://tube.example/feeds/videos.xml?accountName=alice"), platform: .peertube))
    }

    // MARK: Generic and invalid

    @Test func unknownAddressesFallBackToGenericDiscovery() {
        #expect(steps("example.com") == [.fetchOrDiscover(url("https://example.com"))])
        #expect(steps("https://example.com/blog/feed.xml?x=1") == [.fetchOrDiscover(url("https://example.com/blog/feed.xml?x=1"))])
        #expect(platform("example.com") == .web)
        #expect(steps("https://example.com/tags/swift") == [.fetchOrDiscover(url("https://example.com/tags/swift"))])
    }

    @Test(arguments: [
        "", "   ", "not a url", "swift", "@alice", "@alice@", "!@lemmy.example", "!swift", "a@b@c",
        "http://example.com/feed",             // plain HTTP is rejected by the default policy
        "https://192.168.1.10/feed",           // private network
        "https://localhost/feed",
        "https://127.0.0.1/rss",
        "https://[::1]/feed",
        "ftp://example.com/feed",
        "javascript:alert(1)",
        "https://user:pass@example.com/feed",  // embedded credentials
        "@alice@10.0.0.1",
        "!swift@printer.local",
        "https://feeds.home.arpa/c/swift",
    ])
    func invalidOrUnsafeInputIsRejected(input: String) {
        #expect(isInvalid(input), "\(input) should be rejected")
    }

    @Test func localSourceModeAllowsPrivateHostsOnlyWhenEnabled() {
        let policy = URLSafetyPolicy(allowLocalSources: true)
        if case let .plan(plan) = ProviderRecognizer.recognize("https://192.168.1.10/feed", policy: policy) {
            #expect(plan.steps == [.fetchOrDiscover(url("https://192.168.1.10/feed"))])
        } else {
            Issue.record("local-source mode should accept a private host")
        }
    }
}

@Suite("Source platform identity")
struct SourcePlatformTests {
    @Test(arguments: [
        ("https://www.youtube.com/xml/feeds/videos.xml?channel_id=UCx", SourcePlatform.youtube),
        ("https://www.youtube.com/feeds/videos.xml?channel_id=UCx", .youtube),
        ("https://www.reddit.com/r/swift/.rss", .reddit),
        ("https://redd.it/abc", .reddit),
        ("https://v.redd.it/abc/HLSPlaylist.m3u8", .reddit),
        ("https://i.redd.it/abc.jpg", .reddit),
        ("https://lemmy.example/feeds/c/swift.xml?sort=Hot", .lemmy),
        ("https://lemmy.example/feeds/u/alice.xml", .lemmy),
        ("https://tube.example/feeds/videos.xml?videoChannelName=x", .peertube),
        ("https://tube.example/feeds/podcast/videos.xml?videoChannelId=1", .peertube),
        ("https://example.tumblr.com/rss", .tumblr),
        ("https://medium.com/feed/@example", .medium),
        ("https://example.medium.com/feed", .medium),
        ("https://example.substack.com/feed", .substack),
        ("https://github.com/example/project/releases.atom", .github),
        ("https://github.com/example", .github),
        ("https://news.ycombinator.com/rss", .hackerNews),
        ("https://bsky.app/profile/did:plc:abc/rss", .bluesky),
        ("https://mastodon.example/@alice.rss", .mastodon),
        ("https://gts.example/@alice/feed.rss", .gotosocial),
        ("https://example.wordpress.com/feed/", .wordpress),
        ("https://example.blogspot.com/feeds/posts/default", .blogger),
        ("https://example.ghost.io/rss/", .ghost),
        ("https://example.bearblog.dev/feed/", .bearBlog),
        ("https://example.micro.blog/feed.xml", .microBlog),
        ("https://micro.blog/posts/example", .microBlog),
        ("https://write.as/example/feed/", .writeAs),
        ("https://gitlab.com/example/project/-/releases.atom", .gitlab),
        ("https://rss.arxiv.org/rss/cs.AI", .arxiv),
        ("https://pypi.org/rss/project/example/releases.xml", .pypi),
        ("https://itch.io/feed/new.xml", .itchIO),
        ("https://example.itch.io/game/devlog.rss", .itchIO),
        ("https://example.com/feed.xml", .web),
        ("https://example.com/@alice/feed.xml", .web),
        ("https://example.com/feed/", .web),
    ])
    func feedURLsMapToPlatforms(feed: String, expected: SourcePlatform) {
        #expect(SourcePlatform.identify(feedURL: URL(string: feed)!, provider: .rss) == expected)
    }

    @Test func accountProvidersMapToTheirPlatform() {
        let profile = URL(string: "https://example.com/@alice")!
        #expect(SourcePlatform.identify(feedURL: profile, provider: .mastodon) == .mastodon)
        #expect(SourcePlatform.identify(feedURL: profile, provider: .bluesky) == .bluesky)
        let source = Source(id: "s", feedURL: URL(string: "https://example.substack.com/feed")!, title: "S")
        #expect(source.platform == .substack)
        let feed = DiscoveredFeed(url: URL(string: "https://medium.com/feed/@x")!, title: nil, provider: .rss)
        #expect(feed.platform == .medium)
    }

    @Test func everyPlatformHasANameAndAHint() {
        for platform in SourcePlatform.allCases {
            #expect(!platform.displayName.isEmpty)
            #expect(!platform.addHint.isEmpty)
            #expect(platform.rawValue.allSatisfy { $0.isASCII && $0.isLetter })
        }
    }

    @Test func catalogListsEachOfferedPlatformOnceWithDocumentation() {
        let ids = ProviderCatalog.recipes.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(SourcePlatform.reddit.rawValue))
        #expect(ProviderCatalog.recipes.first?.platform == .web)
        for recipe in ProviderCatalog.recipes {
            #expect(!recipe.documentation.isEmpty && recipe.documentation.allSatisfy { $0.scheme == "https" })
            #expect(recipe.verifiedOn == "2026-12-12")
            // Every example input is recognised as this platform (or generic for the web recipe).
            for example in recipe.exampleInputs {
                guard case let .plan(plan) = ProviderRecognizer.recognize(example) else {
                    Issue.record("\(example) is not recognised")
                    continue
                }
                if recipe.platform == .peertube {
                    #expect(plan.steps.contains { if case .probe(_, .peertube) = $0 { return true } else { return false } })
                } else if recipe.platform == .gotosocial {
                    // Same handle form as Mastodon; the documented GoToSocial path is probed.
                    #expect(plan.steps.contains { if case .probe(_, .gotosocial) = $0 { return true } else { return false } })
                } else if recipe.platform == .lemmy && example.contains("/c/") {
                    #expect(plan.steps.contains { if case .probe(_, .lemmy) = $0 { return true } else { return false } })
                } else {
                    #expect(plan.platform == recipe.platform, "\(example)")
                }
            }
        }
        #expect(ProviderCatalog.recipes.filter(\.supportsSignIn).map(\.platform) == [.mastodon, .bluesky])
        #expect(ProviderCatalog.excluded.map(\.id) == ["reddit", "apple-podcasts", "youtube-playlists", "vimeo"])
        // Robots.txt services are catalogued (the app offers them only when the user turns them on, issue #36).
        #expect(SourcePlatform.robotsOptIn.allSatisfy { ProviderCatalog.recipe(for: $0)?.method == .pageAutodiscovery })
        #expect(ProviderCatalog.excluded.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func platformNamesResolveInDanish() {
        func resolve(_ value: String.LocalizationValue, _ language: String) -> String {
            String(localized: LocalizedStringResource(value, locale: Locale(identifier: language), bundle: .atURL(Bundle.module.bundleURL)))
        }
        #expect(resolve("Website", "da") == "Websted")
        #expect(resolve("Paste a channel link, such as youtube.com/@name.", "da") == "Indsæt et kanallink, f.eks. youtube.com/@navn.")
        let name = "X"
        #expect(resolve("\(name) does not offer a public feed. Closed platforms cannot be added as sources.", "da")
            == "X tilbyder ikke et offentligt feed. Lukkede platforme kan ikke tilføjes som kilder.")
    }
}

// Issue #30: more providers with documented feeds (ADR-0004, round 2). Synthetic names only.
@Suite("Provider recognition, round 2")
struct ProviderRecognitionRound2Tests {
    @Test func hostedBlogsAreOneLabelBeforeTheDomain() {
        #expect(ProviderRecognizer.isBlogHost("example.wordpress.com", of: "wordpress.com"))
        #expect(!ProviderRecognizer.isBlogHost("example.files.wordpress.com", of: "wordpress.com"))
        #expect(!ProviderRecognizer.isBlogHost("wordpress.com", of: "wordpress.com"))
        #expect(!ProviderRecognizer.isBlogHost("evilwordpress.com", of: "wordpress.com"))
        #expect(!ProviderRecognizer.isBlogHost("example.wordpress.com.evil.example", of: "wordpress.com"))
        #expect(!ProviderRecognizer.isBlogHost("a.b.blogspot.com", of: "blogspot.com"))
        // A WordPress.com media link is not a blog, so no `/feed/` is invented for it.
        if case let .plan(plan) = ProviderRecognizer.recognize("https://example.files.wordpress.com/2020/01/a.jpg") {
            #expect(plan.platform != .wordpress)
        }
    }

    @Test func wordpressComDocumentedFeeds() {
        let site = [ResolutionStep.feed(url("https://example.wordpress.com/feed/"), format: .rss)]
        #expect(steps("example.wordpress.com") == site)
        #expect(steps("https://example.wordpress.com/2026/12/01/a-post/?utm_source=x") == site)
        #expect(steps("https://example.wordpress.com/category/news/") == [.feed(url("https://example.wordpress.com/category/news/feed/"), format: .rss)])
        #expect(steps("https://example.wordpress.com/tag/swift") == [.feed(url("https://example.wordpress.com/tag/swift/feed/"), format: .rss)])
        #expect(steps("https://example.wordpress.com/author/alice/") == [.feed(url("https://example.wordpress.com/author/alice/feed/"), format: .rss)])
        #expect(steps("https://example.wordpress.com/feed/") == [.fetchOrDiscover(url("https://example.wordpress.com/feed/"))])
        #expect(steps("https://example.wordpress.com/category/news/feed/") == [.fetchOrDiscover(url("https://example.wordpress.com/category/news/feed/"))])
        #expect(platform("example.wordpress.com") == .wordpress)
        // WordPress.com's own service hosts and self-hosted sites use generic discovery.
        #expect(steps("https://en.wordpress.com/support/") == [.fetchOrDiscover(url("https://en.wordpress.com/support/"))])
        #expect(platform("https://wordpress.com/") == .web)
        #expect(platform("https://blog.example/feed/") == .web)
    }

    @Test func bloggerDocumentedFeeds() {
        let posts = [ResolutionStep.feed(url("https://example.blogspot.com/feeds/posts/default"), format: .atom)]
        #expect(steps("example.blogspot.com") == posts)
        #expect(steps("https://example.blogspot.com/2026/12/a-post.html") == posts)
        #expect(steps("https://example.blogspot.com/search/label/news") == [.feed(url("https://example.blogspot.com/feeds/posts/default/-/news"), format: .atom)])
        #expect(steps("https://example.blogspot.com/search/label/Good%20News") == [.feed(url("https://example.blogspot.com/feeds/posts/default/-/Good%20News"), format: .atom)])
        #expect(steps("https://example.blogspot.com/feeds/posts/default?alt=rss") == [.fetchOrDiscover(url("https://example.blogspot.com/feeds/posts/default?alt=rss"))])
        #expect(platform("example.blogspot.com") == .blogger)
    }

    @Test func ghostDocumentedFeeds() {
        #expect(steps("example.ghost.io") == [.feed(url("https://example.ghost.io/rss/"), format: .rss)])
        #expect(steps("https://example.ghost.io/a-post/") == [.feed(url("https://example.ghost.io/rss/"), format: .rss)])
        #expect(steps("https://example.ghost.io/tag/news/") == [.feed(url("https://example.ghost.io/tag/news/rss/"), format: .rss)])
        #expect(steps("https://example.ghost.io/author/alice/") == [.feed(url("https://example.ghost.io/author/alice/rss/"), format: .rss)])
        #expect(steps("https://example.ghost.io/rss/") == [.fetchOrDiscover(url("https://example.ghost.io/rss/"))])
        #expect(platform("https://ghost.io/") == .web)
    }

    @Test func bearBlogDocumentedFeeds() {
        #expect(steps("example.bearblog.dev") == [.feed(url("https://example.bearblog.dev/feed/"), format: .atom)])
        #expect(steps("https://example.bearblog.dev/a-post/") == [.feed(url("https://example.bearblog.dev/feed/"), format: .atom)])
        #expect(steps("https://example.bearblog.dev/blog/?q=writing") == [.feed(url("https://example.bearblog.dev/feed/?q=writing"), format: .atom)])
        #expect(steps("https://example.bearblog.dev/feed/?type=rss") == [.fetchOrDiscover(url("https://example.bearblog.dev/feed/?type=rss"))])
        #expect(platform("https://bearblog.dev/") == .web)
    }

    @Test func microBlogDocumentedFeeds() {
        #expect(steps("example.micro.blog") == [.feed(url("https://example.micro.blog/feed.xml"), format: .rss)])
        #expect(steps("https://example.micro.blog/categories/photos/") == [.feed(url("https://example.micro.blog/categories/photos/feed.xml"), format: .rss)])
        #expect(steps("https://example.micro.blog/feed.json") == [.fetchOrDiscover(url("https://example.micro.blog/feed.json"))])
        // A blog's address need not match the username: the profile page's advertised feed is used.
        #expect(steps("https://micro.blog/example") == [.discoverPage(url("https://micro.blog/example"))])
        #expect(isUnsupported("https://micro.blog/discover", name: "Micro.blog"))
        #expect(isUnsupported("https://micro.blog/", name: "Micro.blog"))
        #expect(platform("https://help.micro.blog/t/feeds/94") == .web)
    }

    @Test func writeAsDocumentedFeeds() {
        #expect(steps("write.as/example") == [.feed(url("https://write.as/example/feed/"), format: .rss)])
        #expect(steps("https://write.as/example/a-post") == [.feed(url("https://write.as/example/feed/"), format: .rss)])
        #expect(steps("https://write.as/example/tag:notes") == [.feed(url("https://write.as/example/tag:notes/feed/"), format: .rss)])
        #expect(steps("https://write.as/example/feed/") == [.fetchOrDiscover(url("https://write.as/example/feed/"))])
        #expect(isUnsupported("https://write.as/pricing", name: "Write.as"))
        #expect(isUnsupported("https://write.as/", name: "Write.as"))
    }

    @Test func gitlabProjectsUsersAndGroups() {
        let releases = [ResolutionStep.discoverPage(url("https://gitlab.com/example/project/-/releases"))]
        #expect(steps("gitlab.com/example/project") == releases)
        #expect(steps("https://gitlab.com/example/project.git") == releases)
        #expect(steps("https://gitlab.com/example/project/-/issues/1") == releases)
        #expect(steps("https://gitlab.com/example/subgroup/project/-/tags") == [.discoverPage(url("https://gitlab.com/example/subgroup/project/-/releases"))])
        #expect(steps("https://gitlab.com/example") == [.discoverPage(url("https://gitlab.com/example"))])
        #expect(steps("https://gitlab.com/example/project/-/releases.atom") == [.fetchOrDiscover(url("https://gitlab.com/example/project/-/releases.atom"))])
        #expect(isUnsupported("https://gitlab.com/explore", name: "GitLab"))
        #expect(isUnsupported("https://gitlab.com/", name: "GitLab"))
        #expect(platform("gitlab.com/example/project") == .gitlab)
    }

    @Test func arxivCategoryFeeds() {
        #expect(steps("arxiv.org/list/cs.AI/new") == [.feed(url("https://rss.arxiv.org/rss/cs.AI"), format: .rss)])
        #expect(steps("https://arxiv.org/list/math.QA/recent") == [.feed(url("https://rss.arxiv.org/rss/math.QA"), format: .rss)])
        #expect(steps("https://arxiv.org/archive/q-bio") == [.feed(url("https://rss.arxiv.org/rss/q-bio"), format: .rss)])
        #expect(steps("https://arxiv.org/list/cs.AI+q-bio.NC/new") == [.feed(url("https://rss.arxiv.org/rss/cs.AI+q-bio.NC"), format: .rss)])
        #expect(steps("rss.arxiv.org/atom/cs") == [.fetchOrDiscover(url("https://rss.arxiv.org/atom/cs"))])
        #expect(isUnsupported("https://arxiv.org/abs/2601.00001", name: "arXiv"))
        #expect(isUnsupported("https://arxiv.org/list/cs.AI;drop/new", name: "arXiv"))
        #expect(isUnsupported("https://rss.arxiv.org/", name: "arXiv"))
    }

    @Test func pypiProjectReleasesFeed() {
        let feed = [ResolutionStep.feed(url("https://pypi.org/rss/project/example-package/releases.xml"), format: .rss)]
        #expect(steps("pypi.org/project/example-package") == feed)
        #expect(steps("https://pypi.org/project/example-package/1.2.0/") == feed)
        #expect(steps("https://pypi.org/rss/updates.xml") == [.fetchOrDiscover(url("https://pypi.org/rss/updates.xml"))])
        #expect(isUnsupported("https://pypi.org/", name: "PyPI"))
        #expect(isUnsupported("https://pypi.org/project/-bad-/", name: "PyPI"))
    }

    @Test func itchBrowsePagesAndHomeFeeds() {
        #expect(steps("itch.io") == [.feed(url("https://itch.io/feed/new.xml"), format: .rss)])
        #expect(steps("https://itch.io/games/new-and-popular") == [.feed(url("https://itch.io/games/new-and-popular.xml"), format: .rss)])
        #expect(steps("https://itch.io/games/price-free/tag-pixel-art") == [.feed(url("https://itch.io/games/price-free/tag-pixel-art.xml"), format: .rss)])
        #expect(steps("https://itch.io/feed/featured.xml") == [.fetchOrDiscover(url("https://itch.io/feed/featured.xml"))])
        #expect(isUnsupported("https://itch.io/jams", name: "itch.io"))
        // Creator pages document no feed: generic discovery.
        #expect(steps("https://example.itch.io/a-game") == [.fetchOrDiscover(url("https://example.itch.io/a-game"))])
    }

    @Test func gotosocialDocumentedProfileFeed() {
        #expect(steps("https://gts.example/@alice/feed.rss") == [.fetchOrDiscover(url("https://gts.example/@alice/feed.rss"))])
        #expect(platform("https://gts.example/@alice/feed.rss") == .gotosocial)
    }

    @Test func vimeoIsUnsupportedWithAReason() {
        #expect(isUnsupported("https://vimeo.com/example", name: "Vimeo"))
        #expect(isUnsupported("https://player.vimeo.com/video/1", name: "Vimeo"))
    }

    // MARK: Robots.txt opt-ins (issue #36)

    @Test(arguments: [
        ("https://www.flickr.com/photos/example/", SourcePlatform.flickr), ("flic.kr/p/abc", .flickr),
        ("https://lobste.rs/t/programming.rss", .lobsters), ("lobste.rs", .lobsters),
        ("https://stackoverflow.com/questions/tagged/swift", .stackExchange), ("https://unix.stackexchange.com/feeds", .stackExchange),
        ("superuser.com/questions/1", .stackExchange), ("https://codeberg.org/example/project", .codeberg),
        ("https://codeberg.org/example/project/releases.rss", .codeberg),
    ])
    func robotsServicesUseThePastedAddressOrItsAdvertisedFeeds(input: String, expected: SourcePlatform) {
        guard case let .plan(plan) = ProviderRecognizer.recognize(input) else {
            Issue.record("\(input) is not recognised")
            return
        }
        #expect(plan.platform == expected)
        // Nothing is constructed: the address itself, or the feeds its page advertises.
        #expect(plan.steps.count == 1)
        if case let .fetchOrDiscover(target) = plan.steps.first {
            #expect(SourcePlatform.identify(feedURL: target, provider: .rss) == expected)
        } else {
            Issue.record("\(input) should fetch or discover, got \(plan.steps)")
        }
    }

    @Test func wikipediaResolvesThroughTheMainPageOfItsLanguageSite() {
        let main = [ResolutionStep.discoverPage(url("https://en.wikipedia.org/"))]
        #expect(steps("en.wikipedia.org") == main)
        #expect(steps("https://en.wikipedia.org/wiki/Main_Page") == main)
        #expect(steps("https://en.m.wikipedia.org/wiki/Swift") == main)
        #expect(steps("https://da.wikipedia.org/wiki/Forside") == [.discoverPage(url("https://da.wikipedia.org/"))])
        let api = "https://en.wikipedia.org/w/api.php?action=featuredfeed&feed=potd&feedformat=atom"
        #expect(steps(api) == [.fetchOrDiscover(url(api))])
        #expect(platform(api) == .wikipedia)
        // The portal has no language site: the address itself, labelled Wikipedia.
        #expect(steps("https://www.wikipedia.org/") == [.fetchOrDiscover(url("https://www.wikipedia.org/"))])
        #expect(platform("https://www.wikipedia.org/") == .wikipedia)
        // A pasted feed address is used as is, not swapped for the main page's featured feeds.
        let recent = "https://en.wikipedia.org/wiki/Special:RecentChanges?feed=atom"
        #expect(steps(recent) == [.fetchOrDiscover(url(recent))])
        // Sister projects share the switch; Wikimedia's image host does not (it follows "Load images").
        #expect(platform("https://en.wiktionary.org/wiki/Wiktionary:Main_Page") == .wikipedia)
        #expect(platform("https://commons.wikimedia.org/wiki/Main_Page") == .wikipedia)
        #expect(SourcePlatform.robotsOptInPlatform(host: "upload.wikimedia.org") == nil)
        #expect(SourcePlatform.robotsOptInPlatform(host: "stackapps.com") == .stackExchange)
    }

    @Test func robotsServiceHostsAndSubdomainsAreIdentified() {
        func identify(_ string: String) -> SourcePlatform { SourcePlatform.identify(feedURL: url(string), provider: .rss) }
        #expect(identify("https://www.flickr.com/services/feeds/photos_public.gne?tags=cats") == .flickr)
        #expect(identify("https://lobste.rs/rss") == .lobsters)
        #expect(identify("https://meta.stackexchange.com/feeds") == .stackExchange)
        #expect(identify("https://askubuntu.com/feeds/tag/bash") == .stackExchange)
        #expect(identify("https://mathoverflow.net/feeds") == .stackExchange)
        #expect(identify("https://fr.wikipedia.org/w/api.php?action=featuredfeed&feed=featured") == .wikipedia)
        #expect(identify("https://codeberg.org/example.rss") == .codeberg)
        #expect(identify("https://lobste.rs./rss") == .lobsters)
        // Lookalikes and separate CDN domains are not the service.
        #expect(identify("https://notlobste.rs/rss") == .web)
        #expect(identify("https://codeberg.org.example.com/feed") == .web)
        #expect(identify("https://live.staticflickr.com/1/2.jpg") == .web)
        #expect(identify("https://upload.wikimedia.org/a.png") == .web)
        #expect(SourcePlatform.robotsOptIn.allSatisfy { $0.asksNotToBeFetched })
        #expect(!SourcePlatform.youtube.asksNotToBeFetched && !SourcePlatform.web.asksNotToBeFetched)
    }

    @Test func robotsServiceStringsResolveInDanish() {
        func resolve(_ value: String.LocalizationValue, _ language: String) -> String {
            String(localized: LocalizedStringResource(value, locale: Locale(identifier: language), bundle: .atURL(Bundle.module.bundleURL)))
        }
        #expect(resolve("Paste a repository or user link, such as codeberg.org/name/project.", "da")
            == "Indsæt et repository- eller brugerlink, f.eks. codeberg.org/navn/projekt.")
        #expect(resolve("Stack Exchange", "da") == "Stack Exchange")
        #expect(resolve("Vimeo has discontinued its RSS feeds.", "da") == "Vimeo er holdt op med at tilbyde RSS-feeds.")
    }
}

@Suite("Recognition and trailing root dots")
struct RecognitionTrailingDotTests {
    @Test("A trailing dot does not hide a platform from recognition (issue #52)")
    func trailingDot() {
        for (plain, dotted) in [("https://music.youtube.com/watch?v=1", "https://music.youtube.com./watch?v=1"),
                                ("https://old.reddit.com/r/swift", "https://old.reddit.com./r/swift"),
                                ("https://player.vimeo.com/video/1", "https://player.vimeo.com./video/1"),
                                ("https://staff.tumblr.com/", "https://staff.tumblr.com./")] {
            let expected = ProviderRecognizer.recognize(plain)
            let actual = ProviderRecognizer.recognize(dotted)
            switch (expected, actual) {
            case (.unsupported(let a, _), .unsupported(let b, _)): #expect(a == b, "\(dotted)")
            case (.plan(let a), .plan(let b)): #expect(a.platform == b.platform, "\(dotted)")
            default: Issue.record("\(dotted): \(actual) vs \(expected)")
            }
        }
    }
}
