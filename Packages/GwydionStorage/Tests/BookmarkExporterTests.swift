import Foundation
import Testing
import GwydionCore
@testable import GwydionStorage

@Suite("BookmarkExporter")
struct BookmarkExporterTests {
    static let bookmarks: [Bookmark] = [
        Bookmark(id: "b", url: URL(string: "https://example.com/b")!, title: "Same time B", sourceTitle: "Src", savedAt: t0),
        Bookmark(id: "old", url: URL(string: "https://example.com/old")!, title: "Oldest", sourceTitle: "Src", savedAt: t0.addingTimeInterval(-3600)),
        Bookmark(
            id: "new",
            itemID: "item-1",
            url: URL(string: "https://example.com/new?x=1&y=2")!,
            title: "Learn [Swift] fast \\ now",
            sourceTitle: "Swift Weekly",
            tags: ["swift", "concurrency"],
            notes: "First line\nSecond line\n\nFourth line",
            savedAt: t0.addingTimeInterval(3600),
            excerpt: "An excerpt"
        ),
        Bookmark(id: "a", url: URL(string: "https://example.com/a")!, title: "Same time A", sourceTitle: "Src", savedAt: t0),
    ]

    @Test("JSON export carries the schema, an ISO-8601 timestamp and bookmarks sorted newest first then by id")
    func json() throws {
        let data = try BookmarkExporter.exportJSON(Self.bookmarks, exportedAt: t0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(BookmarkExportEnvelope.self, from: data)
        #expect(envelope.schema == "gwydion-bookmarks/v1")
        #expect(envelope.exportedAt == t0)
        #expect(envelope.bookmarks.map(\.id) == ["new", "a", "b", "old"])
        #expect(envelope.bookmarks.first == Self.bookmarks[2])

        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"schema\" : \"gwydion-bookmarks\\/v1\"") || text.contains("\"schema\" : \"gwydion-bookmarks/v1\""))
        // Keys are sorted for stable, diffable output.
        let bookmarksKey = try #require(text.range(of: "\"bookmarks\""))
        let exportedKey = try #require(text.range(of: "\"exportedAt\""))
        let schemaKey = try #require(text.range(of: "\"schema\""))
        #expect(bookmarksKey.lowerBound < exportedKey.lowerBound)
        #expect(exportedKey.lowerBound < schemaKey.lowerBound)
    }

    @Test("JSON export is deterministic regardless of input order")
    func jsonDeterministic() throws {
        let a = try BookmarkExporter.exportJSON(Self.bookmarks, exportedAt: t0)
        let b = try BookmarkExporter.exportJSON(Self.bookmarks.reversed(), exportedAt: t0)
        #expect(a == b)
    }

    @Test("Empty JSON export is still a valid envelope")
    func emptyJSON() throws {
        let data = try BookmarkExporter.exportJSON([], exportedAt: t0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(BookmarkExportEnvelope.self, from: data).bookmarks.isEmpty)
    }

    @Test("Markdown export escapes link text and quotes every note line")
    func markdown() {
        let md = BookmarkExporter.exportMarkdown(Self.bookmarks)
        let lines = md.components(separatedBy: "\n")
        #expect(lines.first == "# Gwydion Saved Archive")
        #expect(lines.contains("## [Learn \\[Swift\\] fast \\\\ now](<https://example.com/new?x=1&y=2>)"))
        #expect(lines.contains("- Source: Swift Weekly"))
        #expect(lines.contains("- Tags: swift, concurrency"))
        #expect(lines.contains("- Saved: 2027-01-15T09:00:00Z"))

        if let firstNote = lines.firstIndex(of: "> First line"), firstNote + 4 <= lines.count {
            #expect(Array(lines[firstNote..<(firstNote + 4)]) == ["> First line", "> Second line", "> ", "> Fourth line"])
        } else {
            Issue.record("Quoted notes missing from:\n\(md)")
        }
        // No unquoted note text leaks out of the blockquote.
        #expect(!lines.contains("Second line"))
        #expect(!lines.contains("Fourth line"))
    }

    @Test("Markdown export orders newest first, ties by id")
    func markdownOrder() {
        let md = BookmarkExporter.exportMarkdown(Self.bookmarks)
        let headings = md.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
        #expect(headings.count == 4)
        #expect(headings[0].contains("Learn"))
        #expect(headings[1].contains("Same time A"))
        #expect(headings[2].contains("Same time B"))
        #expect(headings[3].contains("Oldest"))
    }

    @Test("Newlines in titles cannot break out of the heading")
    func titleNewlines() {
        let bookmark = Bookmark(id: "x", url: URL(string: "https://example.com/x")!, title: "Line one\n# Injected", sourceTitle: "S", savedAt: t0)
        let md = BookmarkExporter.exportMarkdown([bookmark])
        #expect(!md.components(separatedBy: "\n").contains("# Injected"))
        #expect(md.contains("## [Line one # Injected](<https://example.com/x>)"))
    }

    @Test("Bookmarks without notes or tags omit those sections")
    func omitsEmptySections() {
        let md = BookmarkExporter.exportMarkdown([Self.bookmarks[0]])
        #expect(!md.contains("- Tags:"))
        #expect(!md.contains("> "))
    }

    @Test("Empty Markdown export says so")
    func emptyMarkdown() {
        #expect(BookmarkExporter.exportMarkdown([]) == "# Gwydion Saved Archive\n\n_No saved bookmarks._")
    }
}
