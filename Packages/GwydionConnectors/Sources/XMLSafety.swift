import Foundation

/// Defence in depth on top of `XMLParser.shouldResolveExternalEntities = false`:
/// syndication and OPML documents never need DTD entity declarations, so any document that
/// declares one anywhere (not just in a prefix) is rejected before parsing. This blocks external
/// entity (XXE) and internal entity-expansion ("billion laughs") payloads.
enum XMLSafety {
    /// `<!ENTITY` in UTF-8 (and every ASCII-compatible encoding), UTF-16 LE/BE and UTF-32 LE/BE. The parser does
    /// not report every declaration to its delegate in every encoding (an external `SYSTEM` entity in a UTF-16
    /// document is not), so the byte check covers the multi-byte forms too (review of PR #55).
    private static let entityMarkers: [Data] = {
        let marker = "<!ENTITY"
        return [
            Data(marker.utf8),
            marker.data(using: .utf16LittleEndian)!,
            marker.data(using: .utf16BigEndian)!,
            marker.data(using: .utf32LittleEndian)!,
            marker.data(using: .utf32BigEndian)!,
        ]
    }()

    /// The byte check, before parsing, in every encoding a feed or OPML file can use. The parser delegates
    /// (`EntityRefusingParserDelegate`) are a second line for declarations the parser does report.
    static func declaresEntities(_ data: Data) -> Bool {
        entityMarkers.contains { data.range(of: $0) != nil }
    }
}

/// Base of the feed and OPML parser delegates: stops the parse at the first entity declaration the parser
/// reports, whatever the document's encoding (issue #52: a UTF-16 document slipped past the byte check and its
/// entities were expanded).
class EntityRefusingParserDelegate: NSObject, XMLParserDelegate {
    /// The document declared an entity and the parse was aborted.
    private(set) var declaredEntity = false

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        refuse(parser)
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser,
        foundUnparsedEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?,
        notationName: String?
    ) {
        refuse(parser)
    }

    private func refuse(_ parser: XMLParser) {
        declaredEntity = true
        parser.abortParsing()
    }
}
