import Foundation
import GwydionCore

/// The built-in smart rules the Filters screen offers as switches (issue #17). Each kind maps to one
/// rule in a `FilterRuleSet`; keyword, muted-source and muted-author rules are lists instead.
public enum SmartRuleKind: String, Sendable, CaseIterable, Hashable, Identifiable {
    case duplicates
    case reposts
    case replies
    case shortPosts
    case linkOnly
    case contentWarning
    case languages

    public var id: String { rawValue }

    /// Stable ID of the rule the Filters screen creates for this kind.
    public var ruleID: String { "smart-\(rawValue)" }

    /// The rule used until the user changes anything: switched off, with a conservative action
    /// (label or collapse for heuristics, Filtered only for exact duplicates and language).
    public var defaultRule: SmartFilterRule {
        switch self {
        case .duplicates:
            return SmartFilterRule(id: ruleID, isEnabled: false, action: .collapse, condition: .duplicates(matchTitles: false))
        case .reposts:
            return SmartFilterRule(id: ruleID, isEnabled: false, action: .label, condition: .reposts)
        case .replies:
            return SmartFilterRule(id: ruleID, isEnabled: false, action: .collapse, condition: .replies)
        case .shortPosts:
            return SmartFilterRule(
                id: ruleID,
                isEnabled: false,
                action: .collapse,
                condition: .shortPosts(minimumCharacters: SmartRuleKind.defaultShortPostMinimum, exemptMedia: true)
            )
        case .linkOnly:
            return SmartFilterRule(id: ruleID, isEnabled: false, action: .label, condition: .linkOnly)
        case .contentWarning:
            return SmartFilterRule(id: ruleID, isEnabled: false, action: .collapse, condition: .contentWarning)
        case .languages:
            return SmartFilterRule(id: ruleID, isEnabled: false, action: .moveToFiltered, condition: .languages(allowed: [], filterUnknown: false))
        }
    }

    public static let defaultShortPostMinimum = 40
}

extension FilterCondition {
    /// The smart rule kind of this condition, or `nil` for keyword and mute rules.
    public var smartKind: SmartRuleKind? {
        switch self {
        case .duplicates: return .duplicates
        case .reposts: return .reposts
        case .replies: return .replies
        case .shortPosts: return .shortPosts
        case .linkOnly: return .linkOnly
        case .contentWarning: return .contentWarning
        case .languages: return .languages
        case .keywords, .mutedSource, .mutedAuthor: return nil
        }
    }
}

extension FilterRuleSet {
    /// The rule of a smart kind: the first rule of that kind in the set (whatever its ID, so an
    /// imported set works), otherwise the switched-off default.
    public func smartRule(_ kind: SmartRuleKind) -> SmartFilterRule {
        rules.first { $0.condition.smartKind == kind } ?? kind.defaultRule
    }

    /// Stores a smart rule, replacing the existing rule of the same kind in place.
    public mutating func setSmartRule(_ rule: SmartFilterRule) {
        guard let kind = rule.condition.smartKind else {
            upsert(rule)
            return
        }
        if let index = rules.firstIndex(where: { $0.condition.smartKind == kind }) {
            rules[index] = SmartFilterRule(id: rules[index].id, isEnabled: rule.isEnabled, action: rule.action, condition: rule.condition)
        } else {
            rules.append(rule)
        }
    }

    public var keywordRules: [SmartFilterRule] {
        rules.filter { if case .keywords = $0.condition { return true } else { return false } }
    }

    public var mutedSourceRules: [SmartFilterRule] {
        rules.filter { if case .mutedSource = $0.condition { return true } else { return false } }
    }

    public var mutedAuthorRules: [SmartFilterRule] {
        rules.filter { if case .mutedAuthor = $0.condition { return true } else { return false } }
    }

    /// Mutes a source (every item moves to Filtered). Returns `false` if it was already muted.
    /// A muted-source rule that was switched off is switched back on.
    @discardableResult
    public mutating func muteSource(id sourceID: String) -> Bool {
        if let index = rules.firstIndex(where: { $0.condition == .mutedSource(sourceID: sourceID) }) {
            let wasActive = rules[index].isEnabled && rules[index].action != FilterAction.none
            rules[index].isEnabled = true
            if rules[index].action == FilterAction.none { rules[index].action = .moveToFiltered }
            return !wasActive
        }
        rules.append(SmartFilterRule(id: SmartFilterRule.makeID(), action: .moveToFiltered, condition: .mutedSource(sourceID: sourceID)))
        return true
    }

    /// Mutes an author within one source (`sourceID`), by handle when the author string carries one
    /// (`SmartFilterRule.authorMuteName(for:)`), so a later display-name change still matches.
    /// Returns `false` if that author was already muted there.
    @discardableResult
    public mutating func muteAuthor(_ author: String, sourceID: String?) -> Bool {
        let name = SmartFilterRule.authorMuteName(for: author)
        guard !name.isEmpty else { return false }
        let key = TextFolding.fold(name.hasPrefix("@") ? String(name.dropFirst()) : name, ignoringDiacritics: true)
        if let index = rules.firstIndex(where: { rule in
            guard case let .mutedAuthor(existing, existingSource) = rule.condition, existingSource == sourceID else { return false }
            let bare = existing.hasPrefix("@") ? String(existing.dropFirst()) : existing
            return TextFolding.fold(bare, ignoringDiacritics: true) == key
        }) {
            let wasActive = rules[index].isEnabled && rules[index].action != FilterAction.none
            rules[index].isEnabled = true
            if rules[index].action == FilterAction.none { rules[index].action = .moveToFiltered }
            return !wasActive
        }
        rules.append(SmartFilterRule(id: SmartFilterRule.makeID(), action: .moveToFiltered, condition: .mutedAuthor(name: name, sourceID: sourceID)))
        return true
    }
}

extension SmartFilterRule {
    /// What to store when muting `author`: its handle (`@alice@example.social`) when the connector
    /// wrote "Name (@handle)", otherwise the whole trimmed author string.
    public static func authorMuteName(for author: String) -> String {
        let trimmed = author.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(")"), let open = trimmed.range(of: "(@", options: .backwards) {
            let handle = trimmed[open.upperBound..<trimmed.index(before: trimmed.endIndex)]
            if !handle.isEmpty, !handle.contains(where: \.isWhitespace) { return "@" + handle }
        }
        return trimmed
    }
}

// MARK: - Persistence

/// Loading the stored rule set, with the one-time migration of the legacy muted-keyword list
/// (`filter.mutedKeywords`, issue #4). Pure, so the app's `UserDefaults` wrapper stays trivial.
public enum FilterRulePersistence {
    public struct Loaded: Sendable, Equatable {
        public let ruleSet: FilterRuleSet
        /// True when the caller should write `ruleSet` back and drop the legacy keywords: a first
        /// launch with this format (with or without legacy keywords to migrate).
        public let shouldPersist: Bool
        /// True when stored data existed but could not be read (for example a format from a newer
        /// app version). The caller must not overwrite it until the user edits the rules.
        public let storedDataUnreadable: Bool
    }

    /// - Parameters:
    ///   - stored: the persisted `gwydion-filter-rules/v1` data, if any.
    ///   - legacyMutedKeywords: the legacy keyword list, if any. Used only when nothing is stored.
    public static func load(stored: Data?, legacyMutedKeywords: [String]?) -> Loaded {
        if let stored {
            if let set = try? FilterRuleSet(jsonData: stored) {
                return Loaded(ruleSet: set, shouldPersist: false, storedDataUnreadable: false)
            }
            return Loaded(ruleSet: .empty, shouldPersist: false, storedDataUnreadable: true)
        }
        return Loaded(
            ruleSet: FilterRuleSet(legacyMutedKeywords: legacyMutedKeywords ?? []),
            shouldPersist: true,
            storedDataUnreadable: false
        )
    }
}
