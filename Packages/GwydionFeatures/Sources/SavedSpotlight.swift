import Foundation
import GwydionCore
#if os(iOS)
import CoreSpotlight
#endif

/// What Spotlight learns about one saved item (issue #54): its title, its source and the start of the user's note.
/// Nothing else (no article text, tags or reading history). The index is kept on the device and managed by iOS
/// (Siri and system search may use it).
public struct SpotlightRecord: Equatable, Sendable {
    /// The bookmark's id: Spotlight's unique identifier, and what a tapped result opens.
    public let id: String
    public let title: String
    public let sourceTitle: String
    /// The first `noteExcerptLength` characters of the note, whitespace collapsed; `nil` without a note.
    public let noteExcerpt: String?

    static let noteExcerptLength = 160
    /// Spotlight's domain for saved items, so turning the setting off clears exactly these.
    static let domain = "app.gwydion.saved"

    public init(bookmark: Bookmark) {
        id = bookmark.id
        let title = bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.isEmpty ? bookmark.url.host ?? bookmark.url.absoluteString : title
        sourceTitle = bookmark.sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        noteExcerpt = Self.excerpt(bookmark.notes)
    }

    /// The text under the title in a result: the source, then the note excerpt.
    public var contentDescription: String {
        [sourceTitle, noteExcerpt ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func excerpt(_ note: String) -> String? {
        let collapsed = note.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > noteExcerptLength else { return collapsed }
        // Cut at the last word boundary inside the limit.
        let cut = collapsed.prefix(noteExcerptLength)
        let trimmed = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return trimmed.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Keeps the on-device Spotlight index of saved items in step with the library. Injected into `AppModel`, so tests
/// and the Mac build use a no-op.
public protocol SavedItemIndexing: Sendable {
    /// Replaces every indexed saved item with `records`.
    func replaceAll(with records: [SpotlightRecord]) async
    func index(_ records: [SpotlightRecord]) async
    func remove(ids: [String]) async
    /// Clears every saved item from the index (the setting was turned off).
    func removeAll() async
}

struct NoSavedItemIndex: SavedItemIndexing {
    func replaceAll(with records: [SpotlightRecord]) async {}
    func index(_ records: [SpotlightRecord]) async {}
    func remove(ids: [String]) async {}
    func removeAll() async {}
}

#if os(iOS)
/// `CSSearchableIndex`, on the device only. Best effort: a failed index update never blocks saving or removing.
///
/// A named index with `NSFileProtectionComplete`: the entries are encrypted while the device is locked, so they
/// are not readable (or searchable) until it is unlocked. An update attempted while locked fails and is retried by
/// the next launch's full sync.
struct SpotlightSavedItemIndex: SavedItemIndexing {
    static let defaultIndexName = "saved"
    /// UI tests use their own named index, so their in-memory library never leaves results in the real one.
    let indexName: String?

    private var index: CSSearchableIndex {
        CSSearchableIndex(name: indexName ?? Self.defaultIndexName, protectionClass: .complete)
    }

    func replaceAll(with records: [SpotlightRecord]) async {
        await removeAll()
        await index(records)
    }

    func index(_ records: [SpotlightRecord]) async {
        guard !records.isEmpty else { return }
        let items = records.map { record in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = record.title
            attributes.contentDescription = record.contentDescription
            attributes.displayName = record.title
            let item = CSSearchableItem(uniqueIdentifier: record.id, domainIdentifier: SpotlightRecord.domain, attributeSet: attributes)
            // Saved items stay until removed; no automatic expiry.
            item.expirationDate = .distantFuture
            return item
        }
        try? await index.indexSearchableItems(items)
    }

    func remove(ids: [String]) async {
        guard !ids.isEmpty else { return }
        try? await index.deleteSearchableItems(withIdentifiers: ids)
    }

    func removeAll() async {
        try? await index.deleteSearchableItems(withDomainIdentifiers: [SpotlightRecord.domain])
    }
}
#endif
