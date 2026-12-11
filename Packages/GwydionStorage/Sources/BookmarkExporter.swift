import Foundation
import GwydionCore

public struct BookmarkExportEnvelope: Sendable, Codable, Equatable {
    public let schema: String
    public let exportedAt: Date
    public let bookmarks: [Bookmark]

    public init(schema: String = "gwydion-bookmarks/v1", exportedAt: Date, bookmarks: [Bookmark]) {
        self.schema = schema
        self.exportedAt = exportedAt
        self.bookmarks = bookmarks
    }
}

public enum BookmarkExporter {
    public static func exportJSON(_ bookmarks: [Bookmark], exportedAt: Date = Date()) throws -> Data {
        let sorted = bookmarks.sorted {
            if $0.savedAt != $1.savedAt { return $0.savedAt > $1.savedAt }
            return $0.id < $1.id
        }
        let envelope = BookmarkExportEnvelope(exportedAt: exportedAt, bookmarks: sorted)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    public static func exportMarkdown(_ bookmarks: [Bookmark]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let sorted = bookmarks.sorted {
            if $0.savedAt != $1.savedAt { return $0.savedAt > $1.savedAt }
            return $0.id < $1.id
        }

        var lines: [String] = ["# Gwydion Saved Archive", ""]
        if sorted.isEmpty {
            lines.append("_No saved bookmarks._")
            return lines.joined(separator: "\n")
        }

        for bookmark in sorted {
            lines.append("## [\(escapeLinkText(bookmark.title))](<\(bookmark.url.absoluteString)>)")
            lines.append("- Source: \(bookmark.sourceTitle)")
            lines.append("- Saved: \(formatter.string(from: bookmark.savedAt))")
            if !bookmark.tags.isEmpty {
                lines.append("- Tags: \(bookmark.tags.joined(separator: ", "))")
            }
            if !bookmark.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("")
                for noteLine in bookmark.notes.split(separator: "\n", omittingEmptySubsequences: false) {
                    lines.append("> \(noteLine)")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeLinkText(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "\\[]".contains(character) { escaped.append("\\") }
            escaped.append(character == "\n" ? " " : character)
        }
        return escaped
    }
}
