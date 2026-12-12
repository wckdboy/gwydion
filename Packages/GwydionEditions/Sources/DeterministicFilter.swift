import Foundation
import GwydionCore

/// Transparent, local, deterministic keyword rules (GWYDION.md §10, first pipeline stage).
/// Feed text is treated strictly as data: it is only compared against user-entered keywords.
/// The first matching enabled rule wins, so results do not depend on dictionary ordering.
/// The explanation is a language-neutral `FilterReason`; the UI localizes it when displayed.
/// Legacy single-item API for `FilterRule` keyword lists. Editions use `SmartFilter`, which runs
/// these rules with the same matching alongside the smart filter rules (issue #17).
public enum DeterministicFilter {
    public static let policyVersion = "deterministic-v1"

    public static func decision(for item: FeedItem, rules: [FilterRule]) -> FilterDecision? {
        let haystack = [item.title, item.summary, item.author ?? ""].joined(separator: "\n")
        for rule in rules where rule.isEnabled && rule.action != .none {
            let keyword = rule.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty else { continue }
            let matched = haystack.range(
                of: keyword,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            ) != nil
            if matched {
                return FilterDecision(
                    itemID: item.id,
                    ruleID: rule.id,
                    category: "mutedKeyword",
                    action: rule.action,
                    explanation: FilterReason.mutedKeyword(keyword).storedValue,
                    policyVersion: policyVersion
                )
            }
        }
        return nil
    }
}
