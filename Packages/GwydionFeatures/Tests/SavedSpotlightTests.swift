import Foundation
import Synchronization
import Testing
import GwydionCore
import GwydionNetworking
import GwydionStorage
@testable import GwydionFeatures

/// Spotlight for saved items (issue #54): what is indexed, and that the index follows saving, editing, removing
/// and the setting.
@Suite("Spotlight records")
struct SpotlightRecordTests {
    private func bookmark(title: String = "A saved article", source: String = "Example News", notes: String = "") -> Bookmark {
        Bookmark(
            id: "bm_1",
            itemID: "i1",
            url: URL(string: "https://example.com/a")!,
            title: title,
            sourceTitle: source,
            tags: ["private-tag"],
            notes: notes,
            savedAt: .now,
            excerpt: "Article text that is not indexed."
        )
    }

    @Test("Title, source and the start of the note; never the article text or tags")
    func mapping() {
        let record = SpotlightRecord(bookmark: bookmark(notes: "  Read this\n again   later. "))
        #expect(record.id == "bm_1")
        #expect(record.title == "A saved article")
        #expect(record.sourceTitle == "Example News")
        #expect(record.noteExcerpt == "Read this again later.")
        #expect(record.contentDescription == "Example News\nRead this again later.")
        #expect(!record.contentDescription.contains("Article text"))
        #expect(!record.contentDescription.contains("private-tag"))
    }

    @Test("No note, no excerpt; an empty title falls back to the link's host")
    func fallbacks() {
        let record = SpotlightRecord(bookmark: bookmark(title: "  ", source: ""))
        #expect(record.noteExcerpt == nil)
        #expect(record.title == "example.com")
        #expect(record.contentDescription.isEmpty)
    }

    @Test("Long notes are cut at a word boundary")
    func longNote() throws {
        let note = String(repeating: "word ", count: 100)
        let excerpt = try #require(SpotlightRecord.excerpt(note))
        #expect(excerpt.hasSuffix("word…"))
        #expect(excerpt.count <= SpotlightRecord.noteExcerptLength + 1)
    }
}

@Suite("Spotlight index follows the library", .serialized)
@MainActor
struct SavedSpotlightModelTests {
    private func model(spotlight: Bool = true) async throws -> (AppModel, RecordingIndex) {
        let preferences = ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.tests.spotlight.\(UUID().uuidString)")!)
        preferences.savedItemsInSpotlight = spotlight
        let index = RecordingIndex()
        let model = AppModel(store: try await GwydionStore.openInMemory(), httpClient: NoHTTP(), preferences: preferences, savedIndex: index)
        await model.loadDemo()
        return (model, index)
    }

    @Test("Saving indexes, editing the note re-indexes, unsaving and removing delete")
    func followsSavedItems() async throws {
        let (model, index) = try await model()
        let item = try #require(model.allItems.first)
        await model.toggleSaved(item)
        let bookmark = try #require(model.bookmarks.first)
        #expect(index.events == [.index([bookmark.id])])

        var edited = bookmark
        edited.notes = "Worth a second look"
        await model.updateBookmark(edited)
        #expect(index.events.last == .index([bookmark.id]))
        #expect(index.lastNote == "Worth a second look")

        await model.toggleSaved(item)
        #expect(index.events.last == .remove([bookmark.id]))

        await model.toggleSaved(item)
        let again = try #require(model.bookmarks.first)
        await model.removeBookmark(again)
        #expect(index.events.last == .remove([again.id]))
    }

    @Test("Turning the setting off clears the index and stops indexing; on re-indexes everything")
    func setting() async throws {
        let (model, index) = try await model()
        for item in model.allItems.prefix(2) { await model.toggleSaved(item) }
        await model.setSavedItemsInSpotlight(false).value
        #expect(index.events.last == .removeAll)

        let third = try #require(model.allItems.dropFirst(2).first)
        await model.toggleSaved(third)
        #expect(index.events.last == .removeAll)

        await model.setSavedItemsInSpotlight(true).value
        #expect(index.events.last == .replaceAll(Set(model.bookmarks.map(\.id))))
        #expect(model.bookmarks.count == 3)
    }
}

private final class RecordingIndex: SavedItemIndexing, Sendable {
    enum Event: Equatable {
        case index([String]), remove([String]), removeAll, replaceAll(Set<String>)
    }

    private let state = Mutex<(events: [Event], note: String?)>(([], nil))
    var events: [Event] { state.withLock { $0.events } }
    var lastNote: String? { state.withLock { $0.note } }

    func replaceAll(with records: [SpotlightRecord]) async {
        state.withLock { $0.events.append(.replaceAll(Set(records.map(\.id)))) }
    }

    func index(_ records: [SpotlightRecord]) async {
        state.withLock {
            $0.events.append(.index(records.map(\.id)))
            $0.note = records.last?.noteExcerpt
        }
    }

    func remove(ids: [String]) async {
        state.withLock { $0.events.append(.remove(ids)) }
    }

    func removeAll() async {
        state.withLock { $0.events.append(.removeAll) }
    }
}

private struct NoHTTP: HTTPClient {
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw GwydionError.offline
    }
}
