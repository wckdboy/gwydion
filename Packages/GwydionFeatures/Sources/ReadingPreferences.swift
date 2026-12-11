import Foundation
import GwydionCore
import GwydionEditions
import Observation

/// Local, user-controlled reading settings persisted in `UserDefaults` (never synced or uploaded).
@MainActor
@Observable
public final class ReadingPreferences {
    private let defaults: UserDefaults

    public var useSerifBody: Bool { didSet { defaults.set(useSerifBody, forKey: Keys.serif) } }
    public var itemBudget: Int { didSet { defaults.set(itemBudget, forKey: Keys.budget) } }
    public var windowDays: Int { didSet { defaults.set(windowDays, forKey: Keys.window) } }
    public var mutedKeywords: [String] { didSet { defaults.set(mutedKeywords, forKey: Keys.muted) } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        useSerifBody = defaults.object(forKey: Keys.serif) as? Bool ?? true
        itemBudget = defaults.object(forKey: Keys.budget) as? Int ?? 50
        windowDays = defaults.object(forKey: Keys.window) as? Int ?? 7
        mutedKeywords = defaults.stringArray(forKey: Keys.muted) ?? []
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
    }
}
