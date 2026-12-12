import Foundation
import GwydionCore

/// Deterministic evaluation of smart filter rules over a candidate set (GWYDION.md §10, issue #17).
///
/// Guarantees:
/// - Pure: the result depends only on the items, the rules and the source titles — never on time,
///   locale, input order (beyond rule order) or hashing.
/// - Strongest action wins (`moveToFiltered` > `collapse` > `label`); ties go to the earlier rule.
/// - Duplicates: the earliest copy (`publishedAt`, then `ingestedAt`, then `id`) stays; items that
///   another rule already moves to Filtered neither count as originals nor get a duplicate reason,
///   so muting a source never hides the copy of its story from another source.
/// - Feed text is only compared with user-entered values; it is never interpreted.
public enum SmartFilter {
    public static let policyVersion = "deterministic-v2"

    /// Decisions keyed by item ID, for every item at least one enabled rule matched. `legacyRules`
    /// (the pre-#17 `FilterRule` keyword list) keep their exact old matching — substring in title,
    /// summary and author — and come before `rules` in rule order. `sourceTitles` maps source IDs to
    /// titles for source-title keywords and for reasons that name a source.
    public static func evaluate(
        _ items: [FeedItem],
        rules: [SmartFilterRule],
        legacyRules: [FilterRule] = [],
        sourceTitles: [String: String] = [:]
    ) -> [String: FilterDecision] {
        let cache = FoldCache()
        let program = compile(rules: rules, legacyRules: legacyRules, cache: cache)
        let compiled = program.rules
        guard !compiled.isEmpty, !items.isEmpty else { return [:] }
        let evaluationOrder = program.evaluationOrder

        var best: [String: Match] = [:]
        best.reserveCapacity(items.count)
        var uniqueItems: [FeedItem] = []
        uniqueItems.reserveCapacity(items.count)
        for item in items where best[item.id] == nil {
            var text = ItemText(item: item, sourceTitle: sourceTitles[item.sourceID], program: program, cache: cache)
            var match = Match.none
            // Cheap rules run first; a rule is skipped once it cannot beat the best match so far.
            // The winner is still "strongest action, then earliest rule", whatever the run order.
            for rule in evaluationOrder where match.canBeBeaten(by: rule) {
                if let reason = rule.reason(for: &text) {
                    match = match.stronger(Match(rule: rule, reason: reason))
                }
            }
            best[item.id] = match
            uniqueItems.append(item)
        }

        let duplicateRules = compiled.filter { if case .duplicates = $0.kind { true } else { false } }
        if !duplicateRules.isEmpty {
            let considered = uniqueItems
                .filter { best[$0.id]?.rule?.action != .moveToFiltered }
                .sorted(by: earliestFirst)
            var originalsByMode: [Bool: [String: FeedItem]] = [:]
            for rule in duplicateRules {
                guard case let .duplicates(matchTitles) = rule.kind else { continue }
                if originalsByMode[matchTitles] == nil {
                    originalsByMode[matchTitles] = originals(in: considered, matchTitles: matchTitles, cache: cache)
                }
                for (itemID, original) in originalsByMode[matchTitles] ?? [:] {
                    let source = sourceTitles[original.sourceID] ?? original.sourceID
                    let candidate = Match(rule: rule, reason: .duplicate(originalSource: source))
                    best[itemID] = (best[itemID] ?? .none).stronger(candidate)
                }
            }
        }

        var decisions: [String: FilterDecision] = [:]
        for (itemID, match) in best {
            guard let rule = match.rule, let reason = match.reason else { continue }
            decisions[itemID] = FilterDecision(
                itemID: itemID,
                ruleID: rule.id,
                category: rule.category,
                action: rule.action,
                explanation: reason.storedValue,
                policyVersion: policyVersion
            )
        }
        return decisions
    }

    /// The decision for one item on its own. Duplicate rules need the whole candidate set and are
    /// ignored here; use `evaluate` for editions.
    public static func decision(
        for item: FeedItem,
        rules: [SmartFilterRule],
        sourceTitle: String? = nil
    ) -> FilterDecision? {
        let nonDuplicate = rules.filter { if case .duplicates = $0.condition { false } else { true } }
        let titles = sourceTitle.map { [item.sourceID: $0] } ?? [:]
        return evaluate([item], rules: nonDuplicate, sourceTitles: titles)[item.id]
    }

    /// Earliest first: `publishedAt ASC`, then `ingestedAt ASC`, then `id ASC`.
    static func earliestFirst(_ lhs: FeedItem, _ rhs: FeedItem) -> Bool {
        if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt < rhs.publishedAt }
        if lhs.ingestedAt != rhs.ingestedAt { return lhs.ingestedAt < rhs.ingestedAt }
        return lhs.id < rhs.id
    }

    /// Maps each later copy to the earliest item it duplicates. `items` must be earliest first.
    static func originals(in items: [FeedItem], matchTitles: Bool, cache: FoldCache = FoldCache()) -> [String: FeedItem] {
        var byURL: [String: FeedItem] = [:]
        var byTitle: [String: FeedItem] = [:]
        var result: [String: FeedItem] = [:]
        for item in items {
            let urlKey = item.canonicalURL.flatMap(DuplicateKeys.urlKey)
            let titleKey = matchTitles ? DuplicateKeys.titleKey(item.title, cache: cache) : nil
            var original: FeedItem?
            if let urlKey, let first = byURL[urlKey] {
                original = first
            } else if let titleKey, let first = byTitle[titleKey], first.sourceID != item.sourceID {
                original = first
            }
            // A copy's other key points at the same original, so chains resolve to the earliest item.
            let owner = original ?? item
            if let urlKey, byURL[urlKey] == nil { byURL[urlKey] = owner }
            if let titleKey, byTitle[titleKey] == nil { byTitle[titleKey] = owner }
            if let original { result[item.id] = original }
        }
        return result
    }

    // MARK: - Compilation

    /// Fold modes: index 0 is diacritic-insensitive, 1 is diacritic-sensitive.
    static func mode(ignoringDiacritics: Bool) -> Int { ignoringDiacritics ? 0 : 1 }

    struct Program {
        let rules: [CompiledRule]
        /// Every keyword of both fold modes (IDs are global), or `nil` if there are none. ASCII text
        /// folds the same in both modes, so one scan answers both; other text is scanned per mode
        /// and only that mode's keyword IDs are read from the result.
        let automaton: KeywordAutomaton?

        /// `rules` with keyword rules (which scan text) after all others, each group in rule order.
        var evaluationOrder: [CompiledRule] {
            rules.filter { !$0.scansText } + rules.filter(\.scansText)
        }
    }

    static func compile(rules: [SmartFilterRule], legacyRules: [FilterRule], cache: FoldCache = FoldCache()) -> Program {
        var needles: [[UInt8]] = []
        var wholeWord: [Bool] = []
        func register(_ folded: [UInt8], wholeWord isWhole: Bool) -> Int {
            needles.append(folded)
            wholeWord.append(isWhole)
            return needles.count - 1
        }

        var compiled: [CompiledRule] = []
        for rule in legacyRules where rule.isEnabled && rule.action != .none {
            let keyword = rule.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            let folded = TextFolding.fold(keyword, ignoringDiacritics: true, cache: cache)
            guard !folded.isEmpty else { continue }
            let needle = Needle(original: keyword, id: register(folded, wholeWord: false))
            let kind = CompiledKind.keywords([needle], fields: [.title, .summary, .author], mode: 0)
            compiled.append(CompiledRule(order: compiled.count, id: rule.id, action: rule.action, category: "mutedKeyword", kind: kind))
        }
        for rule in rules where rule.isEnabled && rule.action != .none {
            let kind: CompiledKind?
            if case let .keywords(keyword) = rule.condition {
                let mode = mode(ignoringDiacritics: keyword.ignoresDiacritics)
                var seen = Set<[UInt8]>()
                let ruleNeedles = keyword.keywords.compactMap { raw -> Needle? in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    let folded = TextFolding.fold(trimmed, ignoringDiacritics: keyword.ignoresDiacritics, cache: cache)
                    guard !folded.isEmpty, seen.insert(folded).inserted else { return nil }
                    return Needle(original: trimmed, id: register(folded, wholeWord: keyword.match == .wholeWord))
                }
                kind = ruleNeedles.isEmpty ? nil : .keywords(ruleNeedles, fields: ItemText.fields(for: keyword.scope), mode: mode)
            } else {
                kind = CompiledKind(rule.condition, cache: cache)
            }
            guard let kind else { continue }
            compiled.append(CompiledRule(order: compiled.count, id: rule.id, action: rule.action, category: rule.condition.typeName, kind: kind))
        }
        let automaton = needles.isEmpty ? nil : KeywordAutomaton(needles: needles, wholeWord: wholeWord)
        return Program(rules: compiled, automaton: automaton)
    }

    struct Needle {
        let original: String
        /// Keyword ID in `Program.automaton`.
        let id: Int
    }

    enum CompiledKind {
        case keywords([Needle], fields: [ItemText.Field], mode: Int)
        case duplicates(matchTitles: Bool)
        case reposts
        case replies
        case shortPosts(minimum: Int, exemptMedia: Bool)
        case linkOnly
        case contentWarning
        case languages(Set<String>, filterUnknown: Bool)
        case mutedSource(String)
        case mutedAuthor([UInt8], sourceID: String?)

        /// Non-keyword conditions; `nil` for a rule that can never match (empty allow-list, …).
        init?(_ condition: FilterCondition, cache: FoldCache) {
            switch condition {
            case .keywords:
                return nil
            case let .duplicates(matchTitles):
                self = .duplicates(matchTitles: matchTitles)
            case .reposts: self = .reposts
            case .replies: self = .replies
            case let .shortPosts(minimum, exemptMedia):
                guard minimum > 0 else { return nil }
                self = .shortPosts(minimum: minimum, exemptMedia: exemptMedia)
            case .linkOnly: self = .linkOnly
            case .contentWarning: self = .contentWarning
            case let .languages(allowed, filterUnknown):
                let set = Set(allowed.compactMap(SmartFilter.primaryLanguage))
                guard !set.isEmpty else { return nil }
                self = .languages(set, filterUnknown: filterUnknown)
            case let .mutedSource(sourceID):
                guard !sourceID.isEmpty else { return nil }
                self = .mutedSource(sourceID)
            case let .mutedAuthor(name, sourceID):
                let folded = SmartFilter.authorKey(name, cache: cache)
                guard !folded.isEmpty else { return nil }
                self = .mutedAuthor(folded, sourceID: sourceID.flatMap { $0.isEmpty ? nil : $0 })
            }
        }
    }

    struct CompiledRule {
        let order: Int
        let id: String
        let action: FilterAction
        let category: String
        let kind: CompiledKind

        var scansText: Bool {
            if case .keywords = kind { return true }
            return false
        }

        /// The reason this rule matches the item, or `nil`. Duplicate rules are resolved separately.
        func reason(for text: inout ItemText) -> SmartFilterReason? {
            let item = text.item
            switch kind {
            case let .keywords(needles, fields, mode):
                for needle in needles {
                    for field in fields where text.contains(needle.id, in: field, mode: mode) {
                        return .mutedKeyword(needle.original)
                    }
                }
                return nil
            case .duplicates:
                return nil
            case .reposts:
                return item.isRepost ? .repost : nil
            case .replies:
                return item.isReply ? .reply : nil
            case let .shortPosts(minimum, exemptMedia):
                if exemptMedia, !item.attachments.isEmpty { return nil }
                return text.characterCount(atMost: minimum) < minimum ? .shortPost(minimumCharacters: minimum) : nil
            case .linkOnly:
                return text.isLinkOnly ? .linkOnly : nil
            case .contentWarning:
                let warning = item.contentWarning?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return warning.isEmpty ? nil : .contentWarning
            case let .languages(allowed, filterUnknown):
                guard let language = item.language.flatMap(SmartFilter.primaryLanguage) else {
                    return filterUnknown ? .language("und") : nil
                }
                return allowed.contains(language) ? nil : .language(language)
            case let .mutedSource(sourceID):
                guard item.sourceID == sourceID else { return nil }
                return .mutedSource(text.sourceTitle ?? sourceID)
            case let .mutedAuthor(key, sourceID):
                if let sourceID, item.sourceID != sourceID { return nil }
                guard let author = item.author, text.authorKeys.contains(key) else { return nil }
                return .mutedAuthor(author)
            }
        }
    }

    /// The best match so far for one item.
    struct Match {
        let rule: CompiledRule?
        let reason: SmartFilterReason?

        static let none = Match(rule: nil, reason: nil)

        /// Whether `candidate` would win against this match if it matched.
        func canBeBeaten(by candidate: CompiledRule) -> Bool {
            guard let mine = rule else { return true }
            let myRank = SmartFilter.rank(mine.action), theirRank = SmartFilter.rank(candidate.action)
            return theirRank > myRank || (theirRank == myRank && candidate.order < mine.order)
        }

        func stronger(_ other: Match) -> Match {
            guard let mine = rule else { return other }
            guard let theirs = other.rule else { return self }
            let myRank = SmartFilter.rank(mine.action), theirRank = SmartFilter.rank(theirs.action)
            if theirRank != myRank { return theirRank > myRank ? other : self }
            return theirs.order < mine.order ? other : self
        }
    }

    static func rank(_ action: FilterAction) -> Int {
        switch action {
        case .none: return 0
        case .label: return 1
        case .collapse: return 2
        case .moveToFiltered: return 3
        }
    }

    /// Lowercased primary language subtag (`en-GB` → `en`, `pt_BR` → `pt`), or `nil` if blank.
    static func primaryLanguage(_ tag: String) -> String? {
        let primary = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() }
        guard let primary, !primary.isEmpty else { return nil }
        return primary
    }

    /// Folded author name or handle without a leading `@`.
    static func authorKey(_ text: String, cache: FoldCache) -> [UInt8] {
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.hasPrefix("@") { trimmed = trimmed.dropFirst() }
        return TextFolding.fold(String(trimmed), ignoringDiacritics: true, cache: cache)
    }
}

/// Lazily computed views of one item's text: each field is folded and scanned for keywords at most
/// once per fold mode, however many keyword rules there are.
struct ItemText {
    enum Field: Int, CaseIterable {
        case title, summary, body, author, sourceTitle
    }

    let item: FeedItem
    let sourceTitle: String?
    private let program: SmartFilter.Program
    private let cache: FoldCache
    /// Matched-keyword bitsets, indexed by `mode * Field.allCases.count + field`.
    private var matches: [[UInt64]?] = Array(repeating: nil, count: 2 * Field.allCases.count)
    private var cachedAuthorKeys: Set<[UInt8]>?
    private var cachedLinkOnly: Bool?

    init(item: FeedItem, sourceTitle: String?, program: SmartFilter.Program, cache: FoldCache) {
        self.item = item
        self.sourceTitle = sourceTitle
        self.program = program
        self.cache = cache
    }

    static func fields(for scope: KeywordScope) -> [Field] {
        switch scope {
        case .title: return [.title]
        case .text: return [.summary, .body]
        case .author: return [.author]
        case .sourceTitle: return [.sourceTitle]
        case .any: return [.title, .summary, .body, .author, .sourceTitle]
        }
    }

    private func raw(_ field: Field) -> String {
        switch field {
        case .title: return item.title
        case .summary: return item.summary
        case .body: return item.sanitizedBody
        case .author: return item.author ?? ""
        case .sourceTitle: return sourceTitle ?? ""
        }
    }

    /// Whether keyword `id` of fold `mode` occurs in `field`.
    mutating func contains(_ id: Int, in field: Field, mode: Int) -> Bool {
        let slot = mode * Field.allCases.count + field.rawValue
        if matches[slot] == nil { scan(field, mode: mode) }
        guard let bits = matches[slot], id >> 6 < bits.count else { return false }
        return bits[id >> 6] & (1 << UInt64(id & 63)) != 0
    }

    private mutating func scan(_ field: Field, mode: Int) {
        let slot = mode * Field.allCases.count + field.rawValue
        guard let automaton = program.automaton else {
            matches[slot] = []
            return
        }
        var bits = [UInt64](repeating: 0, count: (automaton.count + 63) / 64)
        let text = raw(field)
        var sameInBothModes = true
        // A summary that is the start of the body (as feeds and connectors usually write it) can
        // only contain keywords the body also contains, so it is not scanned twice.
        if !text.isEmpty, !(field == .summary && Self.isPrefix(item.summary, of: item.sanitizedBody)) {
            let folded = TextFolding.foldReporting(text, ignoringDiacritics: mode == 0, cache: cache)
            sameInBothModes = folded.modeIndependent
            automaton.scan(folded.bytes, into: &bits)
        }
        matches[slot] = bits
        if sameInBothModes {
            // Identical in both fold modes: the same scan answers the other mode's keywords.
            matches[(1 - mode) * Field.allCases.count + field.rawValue] = bits
        }
    }

    /// `summary` (ignoring a trailing ellipsis and whitespace) is a prefix of `body`.
    static func isPrefix(_ summary: String, of body: String) -> Bool {
        guard !body.isEmpty else { return false }
        var prefix = Substring(summary)
        while let last = prefix.last, last == "…" || last.isWhitespace { prefix.removeLast() }
        guard !prefix.isEmpty else { return true }
        return body.utf8.starts(with: prefix.utf8)
    }

    /// Title and body (or the summary when there is no body), as the reader sees them.
    private var displayText: (title: Substring, body: Substring) {
        let body = item.sanitizedBody.isEmpty ? item.summary : item.sanitizedBody
        return (Self.trim(item.title), Self.trim(body))
    }

    func characterCount(atMost limit: Int) -> Int {
        let (title, body) = displayText
        let titleCount = TextFolding.characterCount(title, atMost: limit)
        guard titleCount < limit else { return limit }
        let separator = !title.isEmpty && !body.isEmpty ? 1 : 0
        return titleCount + separator + TextFolding.characterCount(body, atMost: limit)
    }

    var isLinkOnly: Bool {
        mutating get {
            if let cachedLinkOnly { return cachedLinkOnly }
            let (title, body) = displayText
            var value = false
            switch (LinkText.classify(title), LinkText.classify(body)) {
            case (.words, _), (_, .words): value = false
            case (.links, _), (_, .links): value = true
            default: value = false
            }
            cachedLinkOnly = value
            return value
        }
    }

    /// The folded whole author string plus its handle, if it has one ("Name (@handle)" or "@handle").
    var authorKeys: Set<[UInt8]> {
        mutating get {
            if let cachedAuthorKeys { return cachedAuthorKeys }
            var keys = Set<[UInt8]>()
            if let author = item.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
                keys.insert(SmartFilter.authorKey(author, cache: cache))
                if author.hasSuffix(")"), let open = author.range(of: "(@", options: .backwards) {
                    let handle = author[open.upperBound..<author.index(before: author.endIndex)]
                    if !handle.isEmpty { keys.insert(SmartFilter.authorKey(String(handle), cache: cache)) }
                }
            }
            cachedAuthorKeys = keys
            return keys
        }
    }

    private static func trim(_ text: String) -> Substring {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }),
              let last = scalars.lastIndex(where: { !CharacterSet.whitespacesAndNewlines.contains($0) })
        else { return "" }
        return Substring(scalars[first...last])
    }
}
