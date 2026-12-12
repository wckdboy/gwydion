import Foundation
import GwydionCore

/// How a platform's feed is found. Every method uses only what the platform documents (ADR-0004).
public enum ProviderMethod: String, Sendable, Codable, Hashable {
    /// The platform documents a feed URL pattern; the feed URL is built offline.
    case documentedFeedURL
    /// The platform documents that its pages offer feeds; they are found by standard
    /// `<link rel="alternate">` autodiscovery on the page.
    case pageAutodiscovery
    /// Self-hosted software documents a feed path; the server is probed because the software
    /// cannot be told from the address alone.
    case documentedFeedPath
}

/// A public, read-only, documented feed source the UI can offer in a provider picker.
public struct ProviderRecipe: Sendable, Identifiable, Equatable, Hashable {
    public var id: String { platform.rawValue }
    public let platform: SourcePlatform
    public let method: ProviderMethod
    /// Inputs the recogniser accepts, for placeholders and help. Synthetic names only.
    public let exampleInputs: [String]
    /// True when an account sign-in is also offered (home timeline through `AccountService`).
    public let supportsSignIn: Bool
    /// Official documentation the recipe is based on (ADR-0004 records the quotes and dates).
    public let documentation: [URL]
    /// ISO date the documentation was last checked.
    public let verifiedOn: String

    public var displayName: String { platform.displayName }
    public var addHint: String { platform.addHint }
}

/// A platform the owner asked for that Gwydion does not offer, and why. For honest "why not" copy.
public struct ExcludedProvider: Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    /// Proper name, not localized.
    public let name: String
    public let reason: String
}

public enum ProviderCatalog {
    static let verifiedOn = "2026-12-12"

    /// Offered providers, in picker order (generic first).
    public static let recipes: [ProviderRecipe] = [
        recipe(.web, .pageAutodiscovery, ["example.com", "example.com/feed.xml"], docs: [
            "https://www.rssboard.org/rss-autodiscovery",
        ]),
        recipe(.youtube, .documentedFeedURL, ["youtube.com/@example", "youtube.com/channel/UCxxxxxxxxxxxxxxxxxxxxxx"], docs: [
            "https://developers.google.com/youtube/v3/guides/push_notifications",
        ]),
        recipe(.mastodon, .pageAutodiscovery, ["@example@mastodon.social", "mastodon.social/@example"], signIn: true, docs: [
            "https://docs.joinmastodon.org/user/network/",
        ]),
        recipe(.bluesky, .pageAutodiscovery, ["@example.bsky.social", "bsky.app/profile/example.bsky.social"], signIn: true, docs: [
            "https://bsky.app/profile/bsky.app/post/3kh5rjl6bgu2i",
        ]),
        recipe(.lemmy, .documentedFeedPath, ["!example@lemmy.world", "lemmy.world/c/example"], docs: [
            "https://join-lemmy.org/docs/contributors/04-api.html",
        ]),
        recipe(.peertube, .documentedFeedPath, ["peertube.example/c/example_channel", "peertube.example/a/example"], docs: [
            "https://docs.joinpeertube.org/api-rest-reference/api/video-feeds",
        ]),
        recipe(.medium, .documentedFeedURL, ["medium.com/@example", "medium.com/example-publication", "medium.com/tag/swift"], docs: [
            "https://help.medium.com/hc/en-us/articles/214874118-Using-RSS-feeds-of-profiles-publications-and-topics",
        ]),
        recipe(.substack, .documentedFeedURL, ["example.substack.com"], docs: [
            "https://support.substack.com/hc/en-us/articles/360038239391-Is-there-an-RSS-feed-for-my-publication",
        ]),
        recipe(.tumblr, .pageAutodiscovery, ["example.tumblr.com"], docs: [
            "https://help.tumblr.com/knowledge-base/customizing-your-theme/",
        ]),
        recipe(.github, .documentedFeedURL, ["github.com/example/project", "github.com/example"], docs: [
            "https://docs.github.com/en/rest/activity/feeds",
        ]),
        recipe(.hackerNews, .pageAutodiscovery, ["news.ycombinator.com"], docs: [
            "https://news.ycombinator.com/",
        ]),
    ]

    /// Asked for but not offered (ADR-0004). Closed platforms are excluded by charter, not listed here.
    public static var excluded: [ExcludedProvider] {
        [
            ExcludedProvider(id: "reddit", name: "Reddit", reason: SourcePlatform.reddit.addHint),
            ExcludedProvider(
                id: "apple-podcasts",
                name: "Apple Podcasts",
                reason: String(localized: "Apple does not document how to find a show’s RSS feed from an Apple Podcasts link. Paste the show’s RSS feed address instead.", bundle: .module)
            ),
            ExcludedProvider(
                id: "youtube-playlists",
                name: "YouTube",
                reason: String(localized: "YouTube documents feeds for channels only, not playlists. Paste the channel link instead.", bundle: .module)
            ),
        ]
    }

    public static func recipe(for platform: SourcePlatform) -> ProviderRecipe? {
        recipes.first { $0.platform == platform }
    }

    private static func recipe(
        _ platform: SourcePlatform,
        _ method: ProviderMethod,
        _ examples: [String],
        signIn: Bool = false,
        docs: [String]
    ) -> ProviderRecipe {
        ProviderRecipe(
            platform: platform,
            method: method,
            exampleInputs: examples,
            supportsSignIn: signIn,
            documentation: docs.compactMap(URL.init(string:)),
            verifiedOn: verifiedOn
        )
    }
}
