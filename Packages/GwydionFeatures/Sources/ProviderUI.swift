import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI
import Synchronization

/// Which catalog providers the app offers (ADR-0004). The engine knows more than the app may ship.
///
/// YouTube channel feeds are opt-in per user (owner decision 2026-12-12, issue #29): Google documents the feed,
/// but YouTube's robots.txt and Terms raise questions recorded in docs/adr/0004-provider-catalog.md, so the
/// person using the app decides in Settings. While it is off, YouTube is not in the picker, YouTube links are
/// refused with an explanation, and existing YouTube sources are kept but not refreshed. Reddit is never offered.
///
/// Services whose robots.txt asks automated clients not to fetch their feeds (`SourcePlatform.robotsOptIn`:
/// Flickr, Lobsters, Stack Exchange, Wikipedia, Codeberg) work the same way, one switch each (owner decision
/// 2026-12-12, issue #36). Their whole domains, subdomains included, are refused while off.
public struct ProviderAvailability: Sendable, Equatable {
    public var youTubeEnabled: Bool
    /// The `SourcePlatform.robotsOptIn` services the user turned on. Other platforms in the set are ignored.
    public var robotsOptIns: Set<SourcePlatform>

    public init(youTubeEnabled: Bool, robotsOptIns: Set<SourcePlatform> = []) {
        self.youTubeEnabled = youTubeEnabled
        self.robotsOptIns = robotsOptIns
    }

    public func isAvailable(_ platform: SourcePlatform) -> Bool {
        switch platform {
        case .youtube: return youTubeEnabled
        case .reddit: return false
        case _ where platform.asksNotToBeFetched: return robotsOptIns.contains(platform)
        default: return true
        }
    }

    /// Picker order from the catalog (generic web first), without providers that are not available.
    public var offeredRecipes: [ProviderRecipe] {
        ProviderCatalog.recipes.filter { isAvailable($0.platform) }
    }

    /// The switched-off platform an engine `.unsupported(name:)` result refers to (a YouTube video or playlist
    /// link) while YouTube is off. Reddit keeps the engine's own reason (its RSS ended).
    public func heldBack(named name: String) -> SourcePlatform? {
        if name == SourcePlatform.youtube.displayName || name == "YouTube" { return isAvailable(.youtube) ? nil : .youtube }
        return nil
    }

    /// Why the app must not contact `url`, or `nil` if it may. Used by the feed and image HTTP clients, before the
    /// first request and every redirect hop. While YouTube is off this also covers YouTube's image and embed hosts,
    /// so thumbnails of kept YouTube items (or YouTube images embedded in other feeds) do not reach YouTube either.
    /// A robots.txt service that is off is refused on every host of its domains, whatever the path, because
    /// `SourcePlatform.identify` labels any URL on those domains as that service.
    public func refusal(for url: URL) -> String? {
        let platform = SourcePlatform.identify(feedURL: url, provider: .rss)
        if !isAvailable(platform) { return unavailableReason(platform) }
        if !youTubeEnabled, let host = url.host?.lowercased(),
           Self.youTubeMediaDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return unavailableReason(.youtube)
        }
        return nil
    }

    /// YouTube's thumbnail, avatar, privacy-embed and video hosts.
    static let youTubeMediaDomains = ["ytimg.com", "ggpht.com", "youtube-nocookie.com", "googlevideo.com"]

    /// Why a recognised platform cannot be added.
    public func unavailableReason(_ platform: SourcePlatform) -> String {
        switch platform {
        case .youtube:
            return String(localized: "YouTube is turned off. You can turn it on in Settings → YouTube.", bundle: .module)
        case _ where platform.asksNotToBeFetched:
            let name = platform.displayName
            return String(localized: "\(name) is turned off because its robots.txt asks programs not to fetch its feeds. You can turn it on in Settings → Services that ask not to be fetched.", bundle: .module)
        default:
            return platform.addHint
        }
    }
}

/// The current `ProviderAvailability`, readable from any thread. Refresh and the HTTP client's destination check
/// run off the main actor and must see a Settings change immediately, not at the next launch.
public final class ProviderAvailabilityGate: Sendable {
    private let state: Mutex<ProviderAvailability>

    public init(_ availability: ProviderAvailability) {
        state = Mutex(availability)
    }

    public var current: ProviderAvailability {
        state.withLock { $0 }
    }

    func update(_ availability: ProviderAvailability) {
        state.withLock { $0 = availability }
    }
}

extension SourcePlatform {
    /// SF Symbol for badges and the provider picker (the engine layer carries no symbols).
    var symbolName: String {
        switch self {
        case .web: "globe"
        case .youtube: "play.rectangle"
        case .lemmy: "person.3"
        case .peertube: "play.tv"
        case .tumblr: "pencil.and.scribble"
        case .medium: "text.document"
        case .substack: "envelope.open"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .hackerNews: "y.square"
        case .bluesky: "cloud"
        case .mastodon: "bubble.left.and.bubble.right"
        case .gotosocial: "bubble.left.and.text.bubble.right"
        case .wordpress: "w.circle"
        case .blogger: "b.square"
        case .ghost: "doc.richtext"
        case .bearBlog: "pawprint"
        case .microBlog: "text.bubble"
        case .writeAs: "pencil.line"
        case .gitlab: "arrow.triangle.branch"
        case .arxiv: "graduationcap"
        case .pypi: "shippingbox"
        case .itchIO: "gamecontroller"
        case .flickr: "circle.grid.2x1"
        case .lobsters: "l.square"
        case .stackExchange: "questionmark.bubble"
        case .wikipedia: "books.vertical"
        case .codeberg: "mountain.2"
        case .reddit: "bubble.left"
        }
    }
}

/// A small outlined capsule naming a source's platform: symbol plus text, never colour alone.
struct PlatformBadge: View {
    let title: String
    let systemImage: String

    init(platform: SourcePlatform) {
        title = platform.displayName
        systemImage = platform.symbolName
    }

    init(source: Source) {
        if source.provider == .demo {
            self.init(title: String(localized: "Demo Feed", bundle: .module), systemImage: "sparkles")
        } else {
            self.init(platform: source.platform)
        }
    }

    private init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label { Text(verbatim: title) } icon: { Image(systemName: systemImage) }
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.medium))
            .foregroundStyle(GwydionColor.muted)
            .padding(.horizontal, GwydionSpacing.xs)
            .padding(.vertical, 2)
            .overlay { Capsule().strokeBorder(GwydionColor.line, lineWidth: 1) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Platform: \(title)", bundle: .module))
    }
}
