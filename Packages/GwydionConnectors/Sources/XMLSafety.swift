import Foundation

/// Defence in depth on top of `XMLParser.shouldResolveExternalEntities = false`:
/// syndication and OPML documents never need DTD entity declarations, so any document that
/// declares one anywhere (not just in a prefix) is rejected before parsing. This blocks external
/// entity (XXE) and internal entity-expansion ("billion laughs") payloads.
enum XMLSafety {
    private static let entityMarker = Data("<!ENTITY".utf8)

    /// The fast byte check, before parsing. It sees only UTF-8 (and ASCII-compatible) documents; a UTF-16 or
    /// UTF-32 document is caught by `EntityRefusingParserDelegate` while it is parsed.
    static func declaresEntities(_ data: Data) -> Bool {
        data.range(of: entityMarker) != nil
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
