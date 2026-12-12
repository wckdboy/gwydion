import Foundation
import GwydionCore
import GwydionEditions

/// Plain-language names and effects of filter rules (English and Danish). Each effect is one or two
/// whole sentences, so the languages never have to stitch phrases together.
enum FilterRuleText {
    static func title(_ kind: SmartRuleKind) -> String {
        switch kind {
        case .duplicates: String(localized: "Duplicates", bundle: .module)
        case .reposts: String(localized: "Reposts and boosts", bundle: .module)
        case .replies: String(localized: "Replies", bundle: .module)
        case .shortPosts: String(localized: "Short posts", bundle: .module)
        case .linkOnly: String(localized: "Link-only posts", bundle: .module)
        case .contentWarning: String(localized: "Content warnings", bundle: .module)
        case .languages: String(localized: "Languages", bundle: .module)
        }
    }

    static func symbol(_ kind: SmartRuleKind) -> String {
        switch kind {
        case .duplicates: "square.on.square"
        case .reposts: "arrow.2.squarepath"
        case .replies: "arrowshape.turn.up.left"
        case .shortPosts: "text.word.spacing"
        case .linkOnly: "link"
        case .contentWarning: "exclamationmark.bubble"
        case .languages: "character.bubble"
        }
    }

    /// The actions a user can choose (`.none` is expressed by switching a rule off).
    static let choosableActions: [FilterAction] = [.label, .collapse, .moveToFiltered]

    static func actionName(_ action: FilterAction) -> String {
        switch action {
        case .label: String(localized: "Label", bundle: .module)
        case .collapse: String(localized: "Collapse", bundle: .module)
        case .moveToFiltered: String(localized: "Move to Filtered", bundle: .module)
        case .none: String(localized: "Off", bundle: .module)
        }
    }

    static func actionEffect(_ action: FilterAction) -> String {
        switch action {
        case .label: String(localized: "They stay in the edition with a label saying why.", bundle: .module)
        case .collapse: String(localized: "They stay in the edition, collapsed to one line with the reason.", bundle: .module)
        case .moveToFiltered: String(localized: "They move to Filtered, where you can review them and move any back.", bundle: .module)
        case .none: String(localized: "This rule is off.", bundle: .module)
        }
    }

    static func scopeName(_ scope: KeywordScope) -> String {
        switch scope {
        case .any: String(localized: "Anywhere", bundle: .module)
        case .title: String(localized: "Titles", bundle: .module)
        case .text: String(localized: "Post text", bundle: .module)
        case .author: String(localized: "Author names", bundle: .module)
        case .sourceTitle: String(localized: "Source names", bundle: .module)
        }
    }

    static func matchName(_ match: KeywordMatch) -> String {
        switch match {
        case .wholeWord: String(localized: "Whole words", bundle: .module)
        case .substring: String(localized: "Also inside words", bundle: .module)
        }
    }

    /// Localized language name for a BCP 47 code (falls back to the code).
    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// What a rule matches, then what happens to matches (only the first part when the rule is off).
    static func effect(_ rule: SmartFilterRule, sourceTitle: (String) -> String?) -> String {
        let match = matchEffect(rule.condition, sourceTitle: sourceTitle)
        guard rule.isEnabled, rule.action != .none else { return match }
        return match + " " + actionEffect(rule.action)
    }

    static func matchEffect(_ condition: FilterCondition, sourceTitle: (String) -> String?) -> String {
        switch condition {
        case let .keywords(keyword):
            let words = keyword.keywords.map { "“\($0)”" }.formatted(.list(type: .or))
            let scope: String
            switch keyword.scope {
            case .any: scope = String(localized: "Matches \(words) in titles, text, authors or source names.", bundle: .module)
            case .title: scope = String(localized: "Matches \(words) in titles.", bundle: .module)
            case .text: scope = String(localized: "Matches \(words) in post text.", bundle: .module)
            case .author: scope = String(localized: "Matches \(words) in author names.", bundle: .module)
            case .sourceTitle: scope = String(localized: "Matches \(words) in source names.", bundle: .module)
            }
            let match = keyword.match == .wholeWord
                ? String(localized: "Whole words only.", bundle: .module)
                : String(localized: "Also inside longer words.", bundle: .module)
            let accents = keyword.ignoresDiacritics
                ? String(localized: "Accents are ignored.", bundle: .module)
                : String(localized: "Accents must match.", bundle: .module)
            return [scope, match, accents].joined(separator: " ")
        case let .duplicates(matchTitles):
            return matchTitles
                ? String(localized: "Matches later copies of a link, or a near-identical title from another source. The earliest copy stays.", bundle: .module)
                : String(localized: "Matches later copies of a link already in the edition. The earliest copy stays.", bundle: .module)
        case .reposts:
            return String(localized: "Matches boosts and reposts of other people’s posts.", bundle: .module)
        case .replies:
            return String(localized: "Matches replies to other posts.", bundle: .module)
        case let .shortPosts(minimum, exemptMedia):
            let base = String(localized: "Matches posts shorter than \(minimum) characters.", bundle: .module)
            return exemptMedia ? base + " " + String(localized: "Posts with images or other media are kept.", bundle: .module) : base
        case .linkOnly:
            return String(localized: "Matches posts that are nothing but a link.", bundle: .module)
        case .contentWarning:
            return String(localized: "Matches posts with a content warning or marked sensitive.", bundle: .module)
        case let .languages(allowed, filterUnknown):
            guard !allowed.isEmpty else {
                return String(localized: "Choose the languages you read. Until then this rule matches nothing.", bundle: .module)
            }
            let names = allowed.map(languageName).formatted(.list(type: .or))
            let base = String(localized: "Matches posts not in \(names).", bundle: .module)
            let unknown = filterUnknown
                ? String(localized: "Posts with no stated language are matched too.", bundle: .module)
                : String(localized: "Posts with no stated language are kept.", bundle: .module)
            return base + " " + unknown
        case let .mutedSource(sourceID):
            let title = sourceTitle(sourceID) ?? String(localized: "Removed source", bundle: .module)
            return String(localized: "Every item from “\(title)”.", bundle: .module)
        case let .mutedAuthor(name, sourceID):
            if let sourceID {
                let title = sourceTitle(sourceID) ?? String(localized: "Removed source", bundle: .module)
                return String(localized: "Every post by “\(name)” in “\(title)”.", bundle: .module)
            }
            return String(localized: "Every post by “\(name)”.", bundle: .module)
        }
    }

    /// Languages offered in the allow-list picker (BCP 47 primary subtags), in this order.
    static let commonLanguages = [
        "en", "da", "sv", "nb", "de", "nl", "fr", "es", "pt", "it", "fi", "is", "pl", "uk", "ru", "tr", "ar", "he", "hi", "ja", "ko", "zh",
    ]
}
