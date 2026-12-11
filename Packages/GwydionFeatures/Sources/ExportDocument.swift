import SwiftUI
import UniformTypeIdentifiers

/// In-memory export file for `fileExporter` (OPML, JSON, Markdown). Never contains secrets.
struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.xml, .json, .plainText]

    var data: Data
    var contentType: UTType

    init(data: Data, contentType: UTType) {
        self.data = data
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        contentType = configuration.contentType
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension UTType {
    static let opml = UTType(filenameExtension: "opml", conformingTo: .xml) ?? .xml
    static let markdownText = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}
