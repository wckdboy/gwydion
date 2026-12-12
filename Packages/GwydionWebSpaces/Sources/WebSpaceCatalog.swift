import Foundation

/// A suggested web space: a closed social website the user can open in its own isolated space (ADR-0006).
///
/// Only sites whose website works in a mobile browser are suggested. Each start URL is the platform's own HTTPS
/// address. `hosts` are the platform's own domains plus the sign-in and media (CDN) domains it navigates through;
/// any other address leaves the space after asking.
public struct WebSpaceSuggestion: Identifiable, Hashable, Sendable {
    public let id: String
    /// Platform name (a proper noun; not translated).
    public let title: String
    public let startURL: URL
    public let hosts: [String]

    init(id: String, title: String, startURL: String, hosts: [String]) {
        self.id = id
        self.title = title
        // Literal HTTPS URLs, checked by the catalog tests.
        self.startURL = URL(string: startURL)!
        self.hosts = hosts
    }

    /// A new space for this suggestion, with its own new data store.
    public func makeSpace(now: Date = Date()) -> WebSpace {
        WebSpace(title: title, startURL: startURL, allowedHosts: hosts, catalogID: id, createdAt: now)
    }
}

/// A platform that was asked for but is not suggested, with the reason. It can still be added as a custom space.
public struct WebSpaceExclusion: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let reason: String
}

public enum WebSpaceCatalog {
    /// Sign-in providers that many sites hand over to ("Sign in with Google / Apple"). They open inside every space,
    /// with that space's own data store, so the sign-in lands back in the space. Google may refuse to sign in
    /// inside an embedded browser; the site's own sign-in or Open in Safari remain (ADR-0006).
    public static let sharedSignInHosts = ["accounts.google.com", "appleid.apple.com"]

    /// Suggested spaces, in picker order. Checked 2026-12-12 (ADR-0006).
    public static let suggestions: [WebSpaceSuggestion] = [
        WebSpaceSuggestion(id: "x", title: "X", startURL: "https://x.com/", hosts: ["x.com", "twitter.com", "t.co", "twimg.com"]),
        WebSpaceSuggestion(
            id: "instagram",
            title: "Instagram",
            startURL: "https://www.instagram.com/",
            hosts: ["instagram.com", "cdninstagram.com", "facebook.com", "fbcdn.net"]
        ),
        WebSpaceSuggestion(
            id: "threads",
            title: "Threads",
            startURL: "https://www.threads.com/",
            hosts: ["threads.com", "threads.net", "instagram.com", "cdninstagram.com", "facebook.com", "fbcdn.net"]
        ),
        WebSpaceSuggestion(
            id: "facebook",
            title: "Facebook",
            startURL: "https://www.facebook.com/",
            hosts: ["facebook.com", "fb.com", "fb.watch", "fbcdn.net", "messenger.com"]
        ),
        WebSpaceSuggestion(
            id: "tiktok",
            title: "TikTok",
            startURL: "https://www.tiktok.com/",
            hosts: ["tiktok.com", "tiktokcdn.com", "tiktokcdn-us.com", "tiktokv.com", "tiktokv.us"]
        ),
        WebSpaceSuggestion(
            id: "linkedin",
            title: "LinkedIn",
            startURL: "https://www.linkedin.com/",
            hosts: ["linkedin.com", "licdn.com", "lnkd.in"]
        ),
        WebSpaceSuggestion(
            id: "reddit",
            title: "Reddit",
            startURL: "https://www.reddit.com/",
            hosts: ["reddit.com", "redd.it", "redditstatic.com", "redditmedia.com"]
        ),
        WebSpaceSuggestion(
            id: "pinterest",
            title: "Pinterest",
            startURL: "https://www.pinterest.com/",
            // Pinterest moves some visitors to a country domain; the common ones are listed, others ask first.
            hosts: ["pinterest.com", "pinimg.com", "pin.it", "pinterest.dk", "pinterest.co.uk", "pinterest.de", "pinterest.se"]
        ),
        WebSpaceSuggestion(
            id: "youtube",
            title: "YouTube",
            startURL: "https://m.youtube.com/",
            hosts: ["youtube.com", "youtu.be", "ytimg.com", "googlevideo.com", "ggpht.com", "consent.google.com"]
        ),
        WebSpaceSuggestion(
            id: "twitch",
            title: "Twitch",
            startURL: "https://www.twitch.tv/",
            hosts: ["twitch.tv", "ttvnw.net", "jtvnw.net", "twitchcdn.net", "twitchsvc.net"]
        ),
    ]

    /// Asked for (issue #43) but not suggested, because their websites do not support phone browsers.
    public static var exclusions: [WebSpaceExclusion] {
        [
            WebSpaceExclusion(
                id: "snapchat",
                title: "Snapchat",
                reason: String(localized: "Snapchat for Web supports computer browsers only, not phones.", bundle: .module)
            ),
            WebSpaceExclusion(
                id: "discord",
                title: "Discord",
                reason: String(localized: "Discord does not support its web app in mobile browsers.", bundle: .module)
            ),
        ]
    }

    public static func suggestion(id: String) -> WebSpaceSuggestion? {
        suggestions.first { $0.id == id }
    }
}
