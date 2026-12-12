import Foundation

/// Why an edition entry was filtered, in the language-neutral form that is persisted in
/// `FilterDecision.explanation` and `edition_entries.filter_explanation` (issue #17: every smart
/// filter rule type). The UI turns it into a sentence in the reader's language at display time
/// (`localizedExplanation`), so changing the app language never leaves stored English text behind.
///
/// Stored format: `<code>` or `<code>:<argument>`, with the argument kept verbatim (it may itself
/// contain `:`). Codes are a persisted contract; add new ones, never rename existing ones.
/// - `muted-keyword:<keyword>` — the item matched the user's muted keyword `<keyword>`.
/// - `duplicate:<source title>` — an earlier item with the same link or title came from `<source title>`.
/// - `repost` — the item re-shares another author's post (boost/repost).
/// - `reply` — the item replies to another post.
/// - `short-post:<n>` — the item's text is shorter than `<n>` characters.
/// - `link-only` — the item's text is nothing but one or more links.
/// - `content-warning` — the author or provider marked the item sensitive or with a warning.
/// - `language:<code>` — the item's language `<code>` is not on the user's allow-list.
/// - `muted-source:<source title>` — the item comes from a muted source.
/// - `muted-author:<author>` — the item is by a muted author.
///
/// Any other stored text (for example the English sentences written before issue #4) decodes to
/// `.unrecognized` and is shown verbatim, so older editions keep displaying a reason.
public enum SmartFilterReason: Sendable, Equatable, Hashable {
    case mutedKeyword(String)
    case duplicate(originalSource: String)
    case repost
    case reply
    case shortPost(minimumCharacters: Int)
    case linkOnly
    case contentWarning
    case language(String)
    case mutedSource(String)
    case mutedAuthor(String)
    case unrecognized(String)

    private enum Code {
        static let mutedKeyword = "muted-keyword"
        static let duplicate = "duplicate"
        static let repost = "repost"
        static let reply = "reply"
        static let shortPost = "short-post"
        static let linkOnly = "link-only"
        static let contentWarning = "content-warning"
        static let language = "language"
        static let mutedSource = "muted-source"
        static let mutedAuthor = "muted-author"
    }

    public init(storedValue: String) {
        switch storedValue {
        case Code.repost: self = .repost; return
        case Code.reply: self = .reply; return
        case Code.linkOnly: self = .linkOnly; return
        case Code.contentWarning: self = .contentWarning; return
        default: break
        }
        guard let colon = storedValue.firstIndex(of: ":") else {
            self = .unrecognized(storedValue)
            return
        }
        let code = storedValue[..<colon]
        let argument = String(storedValue[storedValue.index(after: colon)...])
        guard !argument.isEmpty else {
            self = .unrecognized(storedValue)
            return
        }
        switch code {
        case Code.mutedKeyword: self = .mutedKeyword(argument)
        case Code.duplicate: self = .duplicate(originalSource: argument)
        case Code.language: self = .language(argument)
        case Code.mutedSource: self = .mutedSource(argument)
        case Code.mutedAuthor: self = .mutedAuthor(argument)
        case Code.shortPost:
            if let minimum = Int(argument), minimum > 0, String(minimum) == argument {
                self = .shortPost(minimumCharacters: minimum)
            } else {
                self = .unrecognized(storedValue)
            }
        default: self = .unrecognized(storedValue)
        }
    }

    public var storedValue: String {
        switch self {
        case let .mutedKeyword(keyword): return "\(Code.mutedKeyword):\(keyword)"
        case let .duplicate(source): return "\(Code.duplicate):\(source)"
        case .repost: return Code.repost
        case .reply: return Code.reply
        case let .shortPost(minimum): return "\(Code.shortPost):\(minimum)"
        case .linkOnly: return Code.linkOnly
        case .contentWarning: return Code.contentWarning
        case let .language(code): return "\(Code.language):\(code)"
        case let .mutedSource(source): return "\(Code.mutedSource):\(source)"
        case let .mutedAuthor(author): return "\(Code.mutedAuthor):\(author)"
        case let .unrecognized(text): return text
        }
    }

    /// A short, human-readable sentence in the current app language (English and Danish catalogs).
    /// Arguments that came from feeds (keywords, source titles, author names) are inserted as plain
    /// data; nothing in them is interpreted. Unrecognized stored text is returned verbatim.
    public var localizedExplanation: String {
        switch self {
        case let .mutedKeyword(keyword):
            return String(localized: "Matches muted keyword “\(keyword)”", bundle: .module)
        case let .duplicate(source):
            return String(localized: "Duplicate of an earlier post from “\(source)”", bundle: .module)
        case .repost:
            return String(localized: "Repost or boost", bundle: .module)
        case .reply:
            return String(localized: "Reply to another post", bundle: .module)
        case let .shortPost(minimum):
            return String(localized: "Shorter than \(minimum) characters", bundle: .module)
        case .linkOnly:
            return String(localized: "Only a link", bundle: .module)
        case .contentWarning:
            return String(localized: "Has a content warning", bundle: .module)
        case let .language(code):
            let name = Locale.current.localizedString(forLanguageCode: code) ?? code
            return String(localized: "Language not on your list: \(name)", bundle: .module)
        case let .mutedSource(source):
            return String(localized: "From muted source “\(source)”", bundle: .module)
        case let .mutedAuthor(author):
            return String(localized: "By muted author “\(author)”", bundle: .module)
        case let .unrecognized(text):
            return text
        }
    }
}

/// The original (issue #4) two-case view of a stored filter reason. Kept so existing exhaustive
/// `switch`es keep compiling; it decodes only `muted-keyword:<keyword>` and reports every other
/// stored value — including the newer smart filter codes — as `.unrecognized`. Use
/// `localizedExplanation` (or `SmartFilterReason`) to display any stored reason correctly.
public enum FilterReason: Sendable, Equatable, Hashable {
    case mutedKeyword(String)
    case unrecognized(String)

    static let mutedKeywordPrefix = "muted-keyword:"

    public init(storedValue: String) {
        if storedValue.hasPrefix(Self.mutedKeywordPrefix) {
            let keyword = String(storedValue.dropFirst(Self.mutedKeywordPrefix.count))
            if !keyword.isEmpty {
                self = .mutedKeyword(keyword)
                return
            }
        }
        self = .unrecognized(storedValue)
    }

    public var storedValue: String {
        switch self {
        case let .mutedKeyword(keyword): return Self.mutedKeywordPrefix + keyword
        case let .unrecognized(text): return text
        }
    }

    /// Every stored reason code, including the smart filter ones.
    public var smartReason: SmartFilterReason { SmartFilterReason(storedValue: storedValue) }

    /// Localized sentence for any stored reason (see `SmartFilterReason.localizedExplanation`).
    public var localizedExplanation: String { smartReason.localizedExplanation }
}
