import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Which catalog providers the app offers (ADR-0004). The engine knows more than the app may ship.
public enum ProviderAvailability {
    /// YouTube channel feeds need the owner's sign-off before release: YouTube's robots.txt and Terms
    /// raise questions recorded in docs/adr/0004-provider-catalog.md ("YouTube terms (owner decision
    /// required)"). Until the owner approves, YouTube is not in the picker and YouTube links are refused
    /// with an explanation. Flip only with that recorded sign-off.
    public static let youTubeApprovedByOwner = false

    public static func isAvailable(_ platform: SourcePlatform) -> Bool {
        switch platform {
        case .youtube: return youTubeApprovedByOwner
        case .reddit: return false
        default: return true
        }
    }

    /// Picker order from the catalog (generic web first), without providers that are not available.
    public static var offeredRecipes: [ProviderRecipe] {
        ProviderCatalog.recipes.filter { isAvailable($0.platform) }
    }

    /// The held-back platform an engine `.unsupported(name:)` result refers to (a YouTube video or playlist link)
    /// while YouTube awaits owner sign-off. Reddit keeps the engine's own reason (its RSS ended).
    public static func heldBack(named name: String) -> SourcePlatform? {
        if name == SourcePlatform.youtube.displayName || name == "YouTube" { return isAvailable(.youtube) ? nil : .youtube }
        return nil
    }

    /// Why a recognised platform cannot be added.
    public static func unavailableReason(_ platform: SourcePlatform) -> String {
        switch platform {
        case .youtube:
            return String(localized: "YouTube is not available in Gwydion yet. It is waiting for a review of YouTube’s terms.", bundle: .module)
        default:
            return platform.addHint
        }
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
