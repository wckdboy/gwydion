import Foundation
import GwydionCore

/// User-controlled rules that shape a new edition. Defaults are proposals pending owner review
/// (GWYDION.md §11): a 7-day reading window and a 50-item budget with an honest omitted count.
public struct EditionPolicy: Sendable, Equatable {
    public static let currentVersion = "edition-v1"

    /// Only items published within this many seconds before the cutoff are eligible. `nil` = no window.
    public var readingWindow: TimeInterval?
    /// Maximum visible (unfiltered) entries. Older eligible items beyond the budget are counted in
    /// `Edition.omittedCount` and remain available in the All view. `nil` = no budget.
    public var itemBudget: Int?
    public var filterRules: [FilterRule]

    public init(
        readingWindow: TimeInterval? = 7 * 24 * 60 * 60,
        itemBudget: Int? = 50,
        filterRules: [FilterRule] = []
    ) {
        self.readingWindow = readingWindow
        self.itemBudget = itemBudget.map { max(1, $0) }
        self.filterRules = filterRules
    }

    public static let `default` = EditionPolicy()
}
