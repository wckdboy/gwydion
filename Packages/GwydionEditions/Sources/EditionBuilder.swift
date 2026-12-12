import Foundation
import GwydionCore

/// Pure, deterministic construction of a frozen edition snapshot (GWYDION.md §11).
public enum EditionBuilder {
    /// Chronological edition order: `publishedAt DESC`, then `ingestedAt DESC`, then stable `id ASC`.
    public static func chronological(_ lhs: FeedItem, _ rhs: FeedItem) -> Bool {
        if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt > rhs.publishedAt }
        if lhs.ingestedAt != rhs.ingestedAt { return lhs.ingestedAt > rhs.ingestedAt }
        return lhs.id < rhs.id
    }

    /// Builds an immutable edition from `candidates` (unhandled items ingested at or before `cutoff`).
    /// Items outside the reading window are excluded; filtered items are kept (and reviewable) but
    /// do not count against the budget or block completion. Filter rules see every eligible item
    /// (including those later omitted by the budget), so duplicate detection does not depend on the
    /// budget. `sourceTitles` (source ID → title) feeds source-title keywords and reasons that name
    /// a source; without it reasons fall back to the source ID.
    public static func build(
        id: String,
        title: String,
        candidates: [FeedItem],
        policy: EditionPolicy,
        createdAt: Date,
        cutoff: Date,
        timeZone: TimeZone,
        sourceTitles: [String: String] = [:]
    ) -> EditionSnapshot {
        let windowStart = policy.readingWindow.map { cutoff.addingTimeInterval(-$0) }
        var seen = Set<String>()
        let eligible = candidates
            .filter { item in
                guard item.ingestedAt <= cutoff else { return false }
                if let windowStart, item.publishedAt < windowStart { return false }
                return seen.insert(item.id).inserted
            }
            .sorted(by: chronological)
        let decisions = SmartFilter.evaluate(
            eligible,
            rules: policy.ruleSet.rules,
            legacyRules: policy.filterRules,
            sourceTitles: sourceTitles
        )

        var entries: [EditionEntry] = []
        var visibleCount = 0
        var omitted = 0
        for item in eligible {
            let decision = decisions[item.id]
            let isFiltered = decision?.action == .moveToFiltered
            if !isFiltered {
                if let budget = policy.itemBudget, visibleCount >= budget {
                    omitted += 1
                    continue
                }
                visibleCount += 1
            }
            entries.append(
                EditionEntry(
                    editionID: id,
                    itemID: item.id,
                    position: entries.count,
                    completionState: .unread,
                    isFiltered: isFiltered,
                    filterExplanation: decision?.explanation,
                    filterAction: decision?.action
                )
            )
        }

        let edition = Edition(
            id: id,
            title: title,
            createdAt: createdAt,
            cutoffAt: cutoff,
            timezoneIdentifier: timeZone.identifier,
            status: .active,
            policyVersion: EditionPolicy.currentVersion,
            omittedCount: omitted
        )
        return EditionSnapshot(edition: edition, entries: entries)
    }

    /// Removes entries whose items were deleted or whose access was revoked. This is the only
    /// mutation of an active edition's membership; it never adds entries or reorders survivors.
    public static func reconcile(_ snapshot: EditionSnapshot, accessibleItemIDs: Set<String>) -> EditionSnapshot {
        var copy = snapshot
        copy.entries = snapshot.entries.filter { accessibleItemIDs.contains($0.itemID) }
        return copy
    }
}
