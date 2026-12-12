import Foundation
import GwydionCore

/// User-controlled rules that shape a new edition. Defaults are proposals pending owner review
/// (GWYDION.md §11): a 7-day reading window and a 50-item budget with an honest omitted count.
public struct EditionPolicy: Sendable, Equatable {
    /// v2 (issue #17): smart filter rules, strongest-action precedence and recorded filter actions.
    public static let currentVersion = "edition-v2"

    /// Only items published within this many seconds before the cutoff are eligible. `nil` = no window.
    public var readingWindow: TimeInterval?
    /// Maximum visible (unfiltered) entries. Older eligible items beyond the budget are counted in
    /// `Edition.omittedCount` and remain available in the All view. `nil` = no budget.
    public var itemBudget: Int?
    /// Legacy keyword rules (title, summary and author substring match). Evaluated before
    /// `ruleSet`; prefer `ruleSet` for new rules.
    public var filterRules: [FilterRule]
    /// Smart filter rules (issue #17). See `FilterRuleSet` and `SmartFilter`.
    public var ruleSet: FilterRuleSet

    public init(
        readingWindow: TimeInterval? = 7 * 24 * 60 * 60,
        itemBudget: Int? = 50,
        filterRules: [FilterRule] = [],
        ruleSet: FilterRuleSet = .empty
    ) {
        self.readingWindow = readingWindow
        self.itemBudget = itemBudget.map { max(1, $0) }
        self.filterRules = filterRules
        self.ruleSet = ruleSet
    }

    public static let `default` = EditionPolicy()
}
