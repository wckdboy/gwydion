import Foundation
import GwydionCore

/// Where a keyword rule looks.
public enum KeywordScope: String, Sendable, Codable, CaseIterable, Hashable {
    case title
    /// The summary and the sanitized body text.
    case text
    case author
    /// The title of the source the item came from.
    case sourceTitle
    /// Title, text, author and source title.
    case any
}

/// How a keyword must appear in the scoped text.
public enum KeywordMatch: String, Sendable, Codable, CaseIterable, Hashable {
    /// Not directly preceded or followed by a letter, digit or combining mark (`øl` matches
    /// "Godt øl!" but not "øllet").
    case wholeWord
    /// Anywhere, including inside longer words (`sport` matches "sports").
    case substring
}

/// A keyword rule: matches when any of `keywords` occurs in `scope`. Matching is always case- and
/// width-insensitive and, unless `ignoresDiacritics` is `false`, diacritic-insensitive (`cafe`
/// matches "Café"; note that this also makes `år` match "ar"). Blank keywords are ignored.
public struct KeywordCondition: Sendable, Equatable, Hashable {
    public var keywords: [String]
    public var scope: KeywordScope
    public var match: KeywordMatch
    public var ignoresDiacritics: Bool

    public init(
        keywords: [String],
        scope: KeywordScope = .any,
        match: KeywordMatch = .wholeWord,
        ignoresDiacritics: Bool = true
    ) {
        self.keywords = keywords
        self.scope = scope
        self.match = match
        self.ignoresDiacritics = ignoresDiacritics
    }
}

/// What a smart filter rule checks. Every condition is deterministic and uses only data already on
/// the item (or its source title); feed text is compared, never interpreted.
public enum FilterCondition: Sendable, Equatable, Hashable {
    /// Keyword match (`SmartFilterReason.mutedKeyword`, naming the keyword that matched).
    case keywords(KeywordCondition)
    /// The same story seen earlier in the candidate set: the same link after normalization
    /// (scheme, `www.`, fragment, trailing slash and `utm_*`/`fbclid`/`gclid`/… removed) or, with
    /// `matchTitles`, a near-identical title from a different source. The earliest item stays;
    /// later copies match (`SmartFilterReason.duplicate`, naming the original's source).
    case duplicates(matchTitles: Bool)
    /// Boosts and reposts (`FeedItem.isRepost`).
    case reposts
    /// Replies to other posts (`FeedItem.isReply`).
    case replies
    /// Title plus text shorter than `minimumCharacters` characters. With `exemptMedia`, items with
    /// attachments (photo posts) never match.
    case shortPosts(minimumCharacters: Int, exemptMedia: Bool)
    /// Posts whose title and text are nothing but links.
    case linkOnly
    /// Items carrying a content warning or a sensitive-media flag (`FeedItem.contentWarning`).
    case contentWarning
    /// Items whose language is not in `allowed` (compared by primary subtag, so `en` allows
    /// `en-GB`). Items without a language never match unless `filterUnknown` is set. An empty
    /// list makes the rule inert.
    case languages(allowed: [String], filterUnknown: Bool)
    /// Every item from one source.
    case mutedSource(sourceID: String)
    /// Items by one author: `name` is compared case- and diacritic-insensitively with the whole
    /// author string or with its handle (`alice@example.social` or `@alice@example.social` matches
    /// "Alice (@alice@example.social)"). With `sourceID`, only items from that source match.
    case mutedAuthor(name: String, sourceID: String?)

    /// Stable type name, used in the JSON format and as `FilterDecision.category`.
    public var typeName: String {
        switch self {
        case .keywords: return "keyword"
        case .duplicates: return "duplicate"
        case .reposts: return "repost"
        case .replies: return "reply"
        case .shortPosts: return "shortPost"
        case .linkOnly: return "linkOnly"
        case .contentWarning: return "contentWarning"
        case .languages: return "language"
        case .mutedSource: return "mutedSource"
        case .mutedAuthor: return "mutedAuthor"
        }
    }
}

/// One user-controlled filter rule. `action` keeps the existing semantics: `.label` annotates,
/// `.collapse` shows the entry collapsed, `.moveToFiltered` moves it to the reviewable Filtered
/// list, and `.none` disables the rule. No action ever deletes an item.
public struct SmartFilterRule: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public var isEnabled: Bool
    public var action: FilterAction
    public var condition: FilterCondition

    public init(id: String, isEnabled: Bool = true, action: FilterAction = .moveToFiltered, condition: FilterCondition) {
        self.id = id
        self.isEnabled = isEnabled
        self.action = action
        self.condition = condition
    }

    /// A fresh, unique rule ID for rules the user creates.
    public static func makeID() -> String { "rule_" + UUID().uuidString.lowercased() }

    /// The equivalent of a legacy `FilterRule`, matching the keyword as a substring anywhere
    /// (`KeywordScope.any`). Note: legacy rules looked only at title, summary and author; the
    /// converted rule also looks at the body text and the source title.
    public init(legacy rule: FilterRule) {
        self.init(
            id: rule.id,
            isEnabled: rule.isEnabled,
            action: rule.action,
            condition: .keywords(KeywordCondition(keywords: [rule.keyword], scope: .any, match: .substring))
        )
    }
}

/// An ordered, versioned set of smart filter rules with a stable JSON format (`jsonData()` /
/// `init(jsonData:)`), suitable for `UserDefaults` or a file. When several enabled rules match an
/// item, the strongest action wins (`moveToFiltered` > `collapse` > `label`); among equally strong
/// rules the earliest in `rules` wins, so the result never depends on dictionary or hash order.
public struct FilterRuleSet: Sendable, Equatable, Hashable {
    /// Identifier written to the JSON `format` field.
    public static let format = "gwydion-filter-rules/v1"

    public var rules: [SmartFilterRule]

    public init(rules: [SmartFilterRule] = []) {
        self.rules = rules
    }

    public static let empty = FilterRuleSet()

    /// Converts the legacy `UserDefaults` muted-keyword list (`filter.mutedKeywords`) into one
    /// keyword rule per keyword, in order. Blank keywords and case-/diacritic-insensitive repeats
    /// are dropped. IDs are `muted-<n>` (as the legacy rules used) so migrating twice gives the same
    /// set. By default each rule matches its keyword as a substring anywhere (`.any`, `.substring`),
    /// close to the legacy behaviour; pass `match: .wholeWord` for stricter rules.
    public init(
        legacyMutedKeywords keywords: [String],
        action: FilterAction = .moveToFiltered,
        scope: KeywordScope = .any,
        match: KeywordMatch = .substring
    ) {
        var seen = Set<[UInt8]>()
        var rules: [SmartFilterRule] = []
        for (index, raw) in keywords.enumerated() {
            let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty, seen.insert(TextFolding.fold(keyword, ignoringDiacritics: true)).inserted else { continue }
            rules.append(SmartFilterRule(
                id: "muted-\(index)",
                action: action,
                condition: .keywords(KeywordCondition(keywords: [keyword], scope: scope, match: match))
            ))
        }
        self.rules = rules
    }

    public func rule(id: String) -> SmartFilterRule? { rules.first { $0.id == id } }

    /// Replaces the rule with the same ID in place, or appends it.
    public mutating func upsert(_ rule: SmartFilterRule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
    }

    public mutating func remove(id: String) {
        rules.removeAll { $0.id == id }
    }

    /// Stable JSON (sorted keys) for persistence.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Decodes `jsonData()` output. Throws for another `format`; skips individual rules it cannot
    /// read (for example rule types from a newer app version) so one bad rule never loses the rest.
    public init(jsonData: Data) throws {
        self = try JSONDecoder().decode(FilterRuleSet.self, from: jsonData)
    }
}

// MARK: - JSON format

/// JSON format `gwydion-filter-rules/v1`:
///
///     {"format": "gwydion-filter-rules/v1",
///      "rules": [
///        {"id": "r1", "enabled": true, "action": "moveToFiltered", "type": "keyword",
///         "keywords": ["crypto"], "scope": "any", "match": "wholeWord", "ignoreDiacritics": true},
///        {"id": "r2", "enabled": true, "action": "moveToFiltered", "type": "duplicate", "matchTitles": true},
///        {"id": "r3", "enabled": true, "action": "label", "type": "repost"},
///        {"id": "r4", "enabled": true, "action": "label", "type": "reply"},
///        {"id": "r5", "enabled": true, "action": "collapse", "type": "shortPost",
///         "minimumCharacters": 40, "exemptMedia": true},
///        {"id": "r6", "enabled": true, "action": "label", "type": "linkOnly"},
///        {"id": "r7", "enabled": true, "action": "collapse", "type": "contentWarning"},
///        {"id": "r8", "enabled": true, "action": "moveToFiltered", "type": "language",
///         "languages": ["en", "da"], "filterUnknown": false},
///        {"id": "r9", "enabled": true, "action": "moveToFiltered", "type": "mutedSource", "sourceID": "src_1"},
///        {"id": "r10", "enabled": true, "action": "moveToFiltered", "type": "mutedAuthor",
///         "author": "@alice@example.social", "sourceID": "src_2"}]}
///
/// `action` is a `FilterAction` raw value. `sourceID` on `mutedAuthor` is optional.
extension FilterRuleSet: Codable {
    private enum CodingKeys: String, CodingKey { case format, rules }

    public enum FormatError: Error, Equatable {
        case unsupportedFormat(String)
    }

    /// Decodes one rule, or nothing if the rule is unreadable.
    private struct LossyRule: Decodable {
        let rule: SmartFilterRule?
        init(from decoder: Decoder) throws { rule = try? SmartFilterRule(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let format = try container.decode(String.self, forKey: .format)
        guard format == Self.format else { throw FormatError.unsupportedFormat(format) }
        var seen = Set<String>()
        rules = try container.decode([LossyRule].self, forKey: .rules)
            .compactMap(\.rule)
            .filter { seen.insert($0.id).inserted }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.format, forKey: .format)
        try container.encode(rules, forKey: .rules)
    }
}

extension SmartFilterRule: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, enabled, action, type
        case keywords, scope, match, ignoreDiacritics
        case matchTitles
        case minimumCharacters, exemptMedia
        case languages, filterUnknown
        case sourceID, author
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        action = try c.decode(FilterAction.self, forKey: .action)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "keyword":
            condition = .keywords(KeywordCondition(
                keywords: try c.decode([String].self, forKey: .keywords),
                scope: try c.decodeIfPresent(KeywordScope.self, forKey: .scope) ?? .any,
                match: try c.decodeIfPresent(KeywordMatch.self, forKey: .match) ?? .wholeWord,
                ignoresDiacritics: try c.decodeIfPresent(Bool.self, forKey: .ignoreDiacritics) ?? true
            ))
        case "duplicate":
            condition = .duplicates(matchTitles: try c.decodeIfPresent(Bool.self, forKey: .matchTitles) ?? true)
        case "repost": condition = .reposts
        case "reply": condition = .replies
        case "shortPost":
            condition = .shortPosts(
                minimumCharacters: try c.decode(Int.self, forKey: .minimumCharacters),
                exemptMedia: try c.decodeIfPresent(Bool.self, forKey: .exemptMedia) ?? true
            )
        case "linkOnly": condition = .linkOnly
        case "contentWarning": condition = .contentWarning
        case "language":
            condition = .languages(
                allowed: try c.decode([String].self, forKey: .languages),
                filterUnknown: try c.decodeIfPresent(Bool.self, forKey: .filterUnknown) ?? false
            )
        case "mutedSource":
            condition = .mutedSource(sourceID: try c.decode(String.self, forKey: .sourceID))
        case "mutedAuthor":
            condition = .mutedAuthor(
                name: try c.decode(String.self, forKey: .author),
                sourceID: try c.decodeIfPresent(String.self, forKey: .sourceID)
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown filter rule type '\(type)'.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(isEnabled, forKey: .enabled)
        try c.encode(action, forKey: .action)
        try c.encode(condition.typeName, forKey: .type)
        switch condition {
        case let .keywords(keyword):
            try c.encode(keyword.keywords, forKey: .keywords)
            try c.encode(keyword.scope, forKey: .scope)
            try c.encode(keyword.match, forKey: .match)
            try c.encode(keyword.ignoresDiacritics, forKey: .ignoreDiacritics)
        case let .duplicates(matchTitles):
            try c.encode(matchTitles, forKey: .matchTitles)
        case .reposts, .replies, .linkOnly, .contentWarning:
            break
        case let .shortPosts(minimum, exemptMedia):
            try c.encode(minimum, forKey: .minimumCharacters)
            try c.encode(exemptMedia, forKey: .exemptMedia)
        case let .languages(allowed, filterUnknown):
            try c.encode(allowed, forKey: .languages)
            try c.encode(filterUnknown, forKey: .filterUnknown)
        case let .mutedSource(sourceID):
            try c.encode(sourceID, forKey: .sourceID)
        case let .mutedAuthor(name, sourceID):
            try c.encode(name, forKey: .author)
            try c.encodeIfPresent(sourceID, forKey: .sourceID)
        }
    }
}
