import Foundation

/// Defence in depth on top of `XMLParser.shouldResolveExternalEntities = false`:
/// syndication and OPML documents never need DTD entity declarations, so any document that
/// declares one anywhere (not just in a prefix) is rejected before parsing. This blocks external
/// entity (XXE) and internal entity-expansion ("billion laughs") payloads.
enum XMLSafety {
    private static let entityMarker = Data("<!ENTITY".utf8)

    static func declaresEntities(_ data: Data) -> Bool {
        data.range(of: entityMarker) != nil
    }
}
