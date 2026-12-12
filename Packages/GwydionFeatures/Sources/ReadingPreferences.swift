import Foundation
import GwydionConnectors
import GwydionCore
import GwydionEditions
import Observation
import SwiftUI

/// How Today lists an edition: rich cards (default) or compact rows.
public enum EditionLayout: String, CaseIterable, Identifiable, Sendable {
    case cards, list

    public var id: String { rawValue }
}

/// App appearance. Dark graphite is the default look (GWYDION.md §5); Light and System stay available.
public enum AppearanceChoice: String, CaseIterable, Identifiable, Sendable {
    case dark, light, system

    public var id: String { rawValue }

    /// `nil` follows the system setting.
    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

/// Local, user-controlled reading settings persisted in `UserDefaults` (never synced or uploaded).
@MainActor
@Observable
public final class ReadingPreferences {
    private let defaults: UserDefaults

    public var useSerifBody: Bool { didSet { defaults.set(useSerifBody, forKey: Keys.serif) } }
    public var itemBudget: Int { didSet { defaults.set(itemBudget, forKey: Keys.budget) } }
    public var windowDays: Int { didSet { defaults.set(windowDays, forKey: Keys.window) } }
    /// Filter rules (`gwydion-filter-rules/v1`, issue #17). Changes apply to the next edition only.
    public var filterRules: FilterRuleSet {
        didSet {
            guard filterRules != oldValue, let data = try? filterRules.jsonData() else { return }
            defaults.set(data, forKey: Keys.ruleSet)
        }
    }
    public var appearance: AppearanceChoice { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    public var editionLayout: EditionLayout { didSet { defaults.set(editionLayout.rawValue, forKey: Keys.layout) } }
    /// Show feed images (contacts image hosts; privacy policy "Images"). Off: cached images only.
    public var loadImages: Bool { didSet { defaults.set(loadImages, forKey: Keys.images) } }
    /// "Play video" (issue #44): video only starts on a tap; this decides whether that tap streams at once.
    /// Default Wi-Fi only: on cellular or in Low Data Mode a tap first says why it waited.
    public var videoPlayback: VideoPlaybackSetting { didSet { defaults.set(videoPlayback.rawValue, forKey: Keys.videoPlayback) } }
    /// YouTube channel feeds, off unless the user turns them on after reading why (ADR-0004, issue #29).
    public var allowYouTube: Bool {
        didSet {
            defaults.set(allowYouTube, forKey: Keys.youTube)
            providerGate.update(providerAvailability)
        }
    }
    /// Services whose robots.txt asks programs not to fetch their feeds, each off unless the user turns it on after
    /// reading why (`SourcePlatform.robotsOptIn`, ADR-0004, issue #36). Stored as their stable raw values.
    public var robotsOptIns: Set<SourcePlatform> {
        didSet {
            defaults.set(robotsOptIns.map(\.rawValue).sorted(), forKey: Keys.robotsOptIns)
            providerGate.update(providerAvailability)
        }
    }
    /// Experimental web spaces (ADR-0006, issue #43): off by default. Turning it off only hides the Spaces tab;
    /// the spaces and their data stay until the user removes them.
    public var webSpacesEnabled: Bool { didSet { defaults.set(webSpacesEnabled, forKey: Keys.webSpaces) } }
    /// Listen's speed multiplier (issue #54), 0.8×–2×.
    public var listenSpeed: Double { didSet { defaults.set(listenSpeed, forKey: Keys.listenSpeed) } }
    /// "Refresh in the background" (issue #54): on by default. Background refreshes only fetch; new items wait
    /// for the next edition.
    public var backgroundRefreshEnabled: Bool { didSet { defaults.set(backgroundRefreshEnabled, forKey: Keys.backgroundRefresh) } }
    /// "Show saved items in Spotlight" (issue #54): on by default; the index stays on the device.
    public var savedItemsInSpotlight: Bool { didSet { defaults.set(savedItemsInSpotlight, forKey: Keys.spotlight) } }
    /// Thread-safe mirror of `providerAvailability` for refresh and network checks off the main actor.
    public let providerGate: ProviderAvailabilityGate

    /// Which providers the app offers now. Views read this, so they update when the setting changes.
    public var providerAvailability: ProviderAvailability {
        ProviderAvailability(youTubeEnabled: allowYouTube, robotsOptIns: robotsOptIns)
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        useSerifBody = defaults.object(forKey: Keys.serif) as? Bool ?? true
        itemBudget = defaults.object(forKey: Keys.budget) as? Int ?? 50
        windowDays = defaults.object(forKey: Keys.window) as? Int ?? 7
        // One-time migration of the legacy muted-keyword list; the old key is not read again.
        let loaded = FilterRulePersistence.load(
            stored: defaults.data(forKey: Keys.ruleSet),
            legacyMutedKeywords: defaults.stringArray(forKey: Keys.legacyMuted)
        )
        filterRules = loaded.ruleSet
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppearanceChoice.init(rawValue:)) ?? .dark
        editionLayout = defaults.string(forKey: Keys.layout).flatMap(EditionLayout.init(rawValue:)) ?? .cards
        loadImages = defaults.object(forKey: Keys.images) as? Bool ?? true
        videoPlayback = defaults.string(forKey: Keys.videoPlayback).flatMap(VideoPlaybackSetting.init(rawValue:)) ?? .wifiOnly
        webSpacesEnabled = defaults.object(forKey: Keys.webSpaces) as? Bool ?? false
        listenSpeed = ListenSpeed.clamped(defaults.object(forKey: Keys.listenSpeed) as? Double ?? 1.0)
        backgroundRefreshEnabled = defaults.object(forKey: Keys.backgroundRefresh) as? Bool ?? true
        savedItemsInSpotlight = defaults.object(forKey: Keys.spotlight) as? Bool ?? true
        let youTube = defaults.object(forKey: Keys.youTube) as? Bool ?? false
        allowYouTube = youTube
        // Unknown or non-opt-in identifiers (a newer or older version's) are ignored, never turned into an opt-in.
        let optIns = Set((defaults.stringArray(forKey: Keys.robotsOptIns) ?? [])
            .compactMap(SourcePlatform.init(rawValue:))
            .filter(\.asksNotToBeFetched))
        robotsOptIns = optIns
        providerGate = ProviderAvailabilityGate(ProviderAvailability(youTubeEnabled: youTube, robotsOptIns: optIns))
        // Stored rules this version cannot fully read (corrupt, or rule types from a newer version that the
        // lossy decoder drops) are kept under a backup key before anything can overwrite them.
        // Each distinct payload is kept (newest first, at most five), so repeated upgrades and downgrades never
        // lose one.
        if let raw = defaults.data(forKey: Keys.ruleSet), (try? loaded.ruleSet.jsonData()) != raw {
            var backups = defaults.array(forKey: Keys.ruleSetBackups) as? [Data] ?? []
            if !backups.contains(raw) {
                backups.insert(raw, at: 0)
                defaults.set(Array(backups.prefix(5)), forKey: Keys.ruleSetBackups)
            }
        }
        if loaded.shouldPersist, let data = try? loaded.ruleSet.jsonData() {
            defaults.set(data, forKey: Keys.ruleSet)
            defaults.removeObject(forKey: Keys.legacyMuted)
        }
    }

    public var editionPolicy: EditionPolicy {
        EditionPolicy(
            readingWindow: windowDays > 0 ? TimeInterval(windowDays) * 86_400 : nil,
            itemBudget: itemBudget > 0 ? itemBudget : nil,
            ruleSet: filterRules
        )
    }

    private enum Keys {
        static let serif = "reader.serif"
        static let budget = "edition.budget"
        static let window = "edition.windowDays"
        /// Legacy (issue #4) keyword list, migrated once into `ruleSet`.
        static let legacyMuted = "filter.mutedKeywords"
        static let ruleSet = "filter.ruleSet"
        /// Raw stored rule sets that could not be read completely (kept, never read back automatically).
        static let ruleSetBackups = "filter.ruleSet.unreadableBackups"
        static let appearance = "app.appearance"
        static let layout = "edition.layout"
        static let images = "media.loadImages"
        static let videoPlayback = "media.videoPlayback"
        static let youTube = "providers.youTube.enabled"
        static let robotsOptIns = "providers.robotsOptIns.enabled"
        static let webSpaces = "experimental.webSpaces"
        static let listenSpeed = "listen.speed"
        static let backgroundRefresh = "refresh.background"
        static let spotlight = "saved.spotlight"
    }
}
