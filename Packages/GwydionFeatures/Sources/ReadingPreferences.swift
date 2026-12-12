import Foundation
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
    public var mutedKeywords: [String] { didSet { defaults.set(mutedKeywords, forKey: Keys.muted) } }
    public var appearance: AppearanceChoice { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    public var editionLayout: EditionLayout { didSet { defaults.set(editionLayout.rawValue, forKey: Keys.layout) } }
    /// Show feed images (contacts image hosts; privacy policy "Images"). Off: cached images only.
    public var loadImages: Bool { didSet { defaults.set(loadImages, forKey: Keys.images) } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        useSerifBody = defaults.object(forKey: Keys.serif) as? Bool ?? true
        itemBudget = defaults.object(forKey: Keys.budget) as? Int ?? 50
        windowDays = defaults.object(forKey: Keys.window) as? Int ?? 7
        mutedKeywords = defaults.stringArray(forKey: Keys.muted) ?? []
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppearanceChoice.init(rawValue:)) ?? .dark
        editionLayout = defaults.string(forKey: Keys.layout).flatMap(EditionLayout.init(rawValue:)) ?? .cards
        loadImages = defaults.object(forKey: Keys.images) as? Bool ?? true
    }

    public var editionPolicy: EditionPolicy {
        EditionPolicy(
            readingWindow: windowDays > 0 ? TimeInterval(windowDays) * 86_400 : nil,
            itemBudget: itemBudget > 0 ? itemBudget : nil,
            filterRules: mutedKeywords.enumerated().map { index, keyword in
                FilterRule(id: "muted-\(index)", keyword: keyword, action: .moveToFiltered)
            }
        )
    }

    private enum Keys {
        static let serif = "reader.serif"
        static let budget = "edition.budget"
        static let window = "edition.windowDays"
        static let muted = "filter.mutedKeywords"
        static let appearance = "app.appearance"
        static let layout = "edition.layout"
        static let images = "media.loadImages"
    }
}
