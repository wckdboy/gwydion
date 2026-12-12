import Foundation
import Testing
import GwydionCore
@testable import GwydionEditions

// Rule-set editing and persistence used by the Filters screen (issue #17). Synthetic data only.

private func item(_ id: String, source: String = "src_a", author: String?) -> FeedItem {
    FeedItem(
        id: id,
        sourceID: source,
        externalID: id,
        author: author,
        publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
        ingestedAt: Date(timeIntervalSince1970: 1_800_000_000),
        title: "A synthetic headline for \(id)",
        summary: "Synthetic summary text.",
        sanitizedBody: "Synthetic body text.",
        contentHash: ContentHasher.sha256Hex(id)
    )
}

@Suite("Filter rule persistence")
struct FilterRulePersistenceTests {
    @Test("First launch without legacy keywords: empty set, written once")
    func firstLaunchEmpty() {
        let loaded = FilterRulePersistence.load(stored: nil, legacyMutedKeywords: nil)
        #expect(loaded.ruleSet == .empty)
        #expect(loaded.shouldPersist)
        #expect(!loaded.storedDataUnreadable)
    }

    @Test("Legacy muted keywords migrate once to keyword rules, blanks and repeats dropped")
    func legacyMigration() throws {
        let loaded = FilterRulePersistence.load(stored: nil, legacyMutedKeywords: ["crypto", "Crypto", "  ", "Café"])
        #expect(loaded.shouldPersist)
        #expect(loaded.ruleSet.rules.map(\.id) == ["muted-0", "muted-3"])
        #expect(loaded.ruleSet.rules.allSatisfy { $0.action == .moveToFiltered && $0.isEnabled })
        #expect(loaded.ruleSet.keywordRules.count == 2)

        // After the write, the stored set wins and the legacy list is ignored.
        let data = try loaded.ruleSet.jsonData()
        let again = FilterRulePersistence.load(stored: data, legacyMutedKeywords: ["something else"])
        #expect(again.ruleSet == loaded.ruleSet)
        #expect(!again.shouldPersist)
    }

    @Test("Unreadable stored data is reported and never replaced silently")
    func unreadableData() {
        let newer = Data(#"{"format":"gwydion-filter-rules/v9","rules":[]}"#.utf8)
        let loaded = FilterRulePersistence.load(stored: newer, legacyMutedKeywords: ["crypto"])
        #expect(loaded.storedDataUnreadable)
        #expect(!loaded.shouldPersist)
        #expect(loaded.ruleSet == .empty)
    }
}

/// Runs a mutating call outside `#expect` (the macro cannot capture `inout` values).
private func mutate(_ set: inout FilterRuleSet, _ body: (inout FilterRuleSet) -> Bool) -> Bool {
    body(&set)
}

@Suite("Filter rule editing")
struct FilterRuleEditingTests {
    @Test("Every smart kind defaults to a switched-off rule with a real action", arguments: SmartRuleKind.allCases)
    func smartDefaults(kind: SmartRuleKind) {
        let rule = FilterRuleSet.empty.smartRule(kind)
        #expect(!rule.isEnabled)
        #expect(rule.action != FilterAction.none)
        #expect(rule.condition.smartKind == kind)
        #expect(rule.id == kind.ruleID)
    }

    @Test("Setting a smart rule replaces the rule of that kind in place, keeping its ID and order")
    func setSmartRuleInPlace() throws {
        var set = FilterRuleSet(rules: [
            SmartFilterRule(id: "imported", isEnabled: false, action: .label, condition: .replies),
            SmartFilterRule(id: "k", condition: .keywords(KeywordCondition(keywords: ["x"]))),
        ])
        var replies = set.smartRule(.replies)
        #expect(replies.id == "imported")
        replies.isEnabled = true
        replies.action = .collapse
        set.setSmartRule(replies)
        #expect(set.rules.map(\.id) == ["imported", "k"])
        #expect(set.rule(id: "imported")?.action == .collapse)
        #expect(set.rule(id: "imported")?.isEnabled == true)

        var short = set.smartRule(.shortPosts)
        short.isEnabled = true
        short.condition = .shortPosts(minimumCharacters: 80, exemptMedia: false)
        set.setSmartRule(short)
        #expect(set.rules.last?.id == SmartRuleKind.shortPosts.ruleID)
        let decoded = try FilterRuleSet(jsonData: set.jsonData())
        #expect(decoded == set)
    }

    @Test("Muting a source is idempotent and switches a disabled mute back on")
    func muteSource() {
        var set = FilterRuleSet.empty
        #expect(mutate(&set) { $0.muteSource(id: "src_a") })
        #expect(!mutate(&set) { $0.muteSource(id: "src_a") })
        #expect(set.mutedSourceRules.count == 1)
        set.rules[0].isEnabled = false
        #expect(mutate(&set) { $0.muteSource(id: "src_a") })
        #expect(set.mutedSourceRules.count == 1)
        #expect(set.rules[0].isEnabled)
        #expect(set.rules[0].action == .moveToFiltered)
    }

    @Test("Muting an author stores the handle, scoped to the source, so a new display name still matches")
    func muteAuthorByHandle() throws {
        var set = FilterRuleSet.empty
        #expect(mutate(&set) { $0.muteAuthor("Alice Example (@alice@example.social)", sourceID: "src_a") })
        #expect(!mutate(&set) { $0.muteAuthor("Alice Renamed (@Alice@example.social)", sourceID: "src_a") })
        #expect(set.mutedAuthorRules.count == 1)
        guard case let .mutedAuthor(name, sourceID) = set.rules[0].condition else {
            Issue.record("Expected a muted-author rule")
            return
        }
        #expect(name == "@alice@example.social")
        #expect(sourceID == "src_a")

        let renamed = item("p1", author: "New Name (@alice@example.social)")
        let decision = try #require(SmartFilter.decision(for: renamed, rules: set.rules))
        #expect(decision.action == .moveToFiltered)
        #expect(SmartFilterReason(storedValue: decision.explanation) == .mutedAuthor("New Name (@alice@example.social)"))
        // Another source's author with the same handle is not muted.
        #expect(SmartFilter.decision(for: item("p2", source: "src_b", author: "Alice (@alice@example.social)"), rules: set.rules) == nil)

        // A muted author in another source is a separate rule.
        #expect(mutate(&set) { $0.muteAuthor("Alice (@alice@example.social)", sourceID: "src_b") })
        #expect(set.mutedAuthorRules.count == 2)
    }

    @Test("Author mute names: handle when present, else the whole trimmed string")
    func authorMuteNames() {
        #expect(SmartFilterRule.authorMuteName(for: "Alice (@alice@example.social)") == "@alice@example.social")
        #expect(SmartFilterRule.authorMuteName(for: "  Jane Doe  ") == "Jane Doe")
        #expect(SmartFilterRule.authorMuteName(for: "Odd (@ spaced handle)") == "Odd (@ spaced handle)")
        #expect(SmartFilterRule.authorMuteName(for: "@bob.example.com") == "@bob.example.com")
        var set = FilterRuleSet.empty
        #expect(!mutate(&set) { $0.muteAuthor("   ", sourceID: nil) })
        #expect(set.rules.isEmpty)
    }
}
