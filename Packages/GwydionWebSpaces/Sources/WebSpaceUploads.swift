import Foundation

/// Temporary copies of files picked for a page's `<input type=file>` (ADR-0006).
///
/// The web view reads the file from this folder while the page uploads it. Each file gets its own folder, so two
/// files with the same name are both kept under their own name. The whole folder is deleted when a space closes, at
/// launch and on "Remove All Spaces": a copy lives no longer than the space it was picked in.
public struct WebSpaceUploads: Sendable {
    public let root: URL

    public init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("WebSpaceUploads", isDirectory: true)) {
        self.root = root
    }

    /// Copies the picked files into new, unique folders and returns the copies, in order. Reads security-scoped
    /// (Files) URLs. Throws, leaving nothing behind, if any file cannot be copied.
    public func copies(of urls: [URL]) throws -> [URL] {
        let fileManager = FileManager.default
        var made: [URL] = []
        do {
            for url in urls {
                let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                made.append(folder)
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try fileManager.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
            }
        } catch {
            for folder in made { try? fileManager.removeItem(at: folder) }
            throw error
        }
        return zip(made, urls).map { folder, url in folder.appendingPathComponent(url.lastPathComponent) }
    }

    /// Deletes every copy.
    public func clear() {
        try? FileManager.default.removeItem(at: root)
    }
}
