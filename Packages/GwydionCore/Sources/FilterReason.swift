import Foundation

/// Why an edition entry was filtered, in the language-neutral form that is persisted in
/// `FilterDecision.explanation` and `edition_entries.filter_explanation`. The UI turns it into a
/// sentence in the reader's language at display time, so changing the app language never leaves
/// stored English text behind.
///
/// Stored format: `<code>:<argument>`, with the argument kept verbatim (it may itself contain `:`).
/// - `muted-keyword:<keyword>` — the item matched the user's muted keyword `<keyword>`.
///
/// Any other stored text (for example the English sentences written before issue #4) decodes to
/// `.unrecognized` and is shown verbatim, so older editions keep displaying a reason.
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
}
