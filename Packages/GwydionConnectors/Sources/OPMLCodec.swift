import Foundation
import GwydionCore

public struct OPMLEntry: Sendable, Equatable, Hashable {
    public let feedURL: URL
    public let siteURL: URL?
    public let title: String
    public let groupName: String
    public let provider: SourceProvider

    public init(
        feedURL: URL,
        siteURL: URL? = nil,
        title: String,
        groupName: String = "General",
        provider: SourceProvider = .rss
    ) {
        self.feedURL = feedURL
        self.siteURL = siteURL
        self.title = title
        self.groupName = groupName
        self.provider = provider
    }
}

public struct OPMLImportResult: Sendable, Equatable {
    public let entries: [OPMLEntry]
    public let rejectedCount: Int
    public let duplicateCount: Int

    public init(entries: [OPMLEntry], rejectedCount: Int, duplicateCount: Int) {
        self.entries = entries
        self.rejectedCount = rejectedCount
        self.duplicateCount = duplicateCount
    }
}

public enum OPMLCodec {
    public static func parse(
        data: Data,
        policy: URLSafetyPolicy = .default
    ) throws -> OPMLImportResult {
        if XMLSafety.declaresEntities(data) {
            throw GwydionError.malformed(String(localized: "XML entity declarations are rejected in OPML.", bundle: .module))
        }

        let delegate = OPMLParserDelegate(policy: policy)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate

        let parsed = parser.parse()
        if delegate.declaredEntity {
            throw GwydionError.malformed(String(localized: "XML entity declarations are rejected in OPML.", bundle: .module))
        }
        guard parsed, delegate.sawOPMLRoot else {
            throw GwydionError.malformed(parser.parserError?.localizedDescription ?? String(localized: "Invalid OPML document.", bundle: .module))
        }

        return OPMLImportResult(
            entries: delegate.entries,
            rejectedCount: delegate.rejectedCount,
            duplicateCount: delegate.duplicateCount
        )
    }

    public static func export(sources: [Source], title: String = "Gwydion Subscriptions") -> String {
        let grouped = Dictionary(grouping: sources, by: \.groupName)
        let sortedGroups = grouped.keys.sorted()

        var lines: [String] = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<opml version="2.0">"#,
            "  <head>",
            "    <title>\(escapeXML(title))</title>",
            "  </head>",
            "  <body>",
        ]

        for group in sortedGroups {
            let groupSources = (grouped[group] ?? []).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            lines.append(#"    <outline text="\#(escapeXML(group))" title="\#(escapeXML(group))">"#)
            for source in groupSources {
                var attrs = [
                    #"type="rss""#,
                    #"text="\#(escapeXML(source.title))""#,
                    #"title="\#(escapeXML(source.title))""#,
                    #"xmlUrl="\#(escapeXML(source.feedURL.absoluteString))""#,
                ]
                if let siteURL = source.siteURL {
                    attrs.append(#"htmlUrl="\#(escapeXML(siteURL.absoluteString))""#)
                }
                lines.append("      <outline \(attrs.joined(separator: " ")) />")
            }
            lines.append("    </outline>")
        }

        lines.append("  </body>")
        lines.append("</opml>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escapeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private final class OPMLParserDelegate: EntityRefusingParserDelegate {
    private let policy: URLSafetyPolicy
    private var groupStack: [String] = []
    private var seenCanonicalURLs: Set<String> = []

    var sawOPMLRoot = false
    var entries: [OPMLEntry] = []
    var rejectedCount = 0
    var duplicateCount = 0

    init(policy: URLSafetyPolicy) {
        self.policy = policy
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if lower == "opml" {
            sawOPMLRoot = true
            return
        }
        guard lower == "outline" else { return }

        // XML attribute names are case-sensitive, so `xmlUrl` and `xmlurl` can both appear. The spec's exact
        // spelling wins; otherwise the first in name order, so the result never depends on dictionary order (and
        // never traps on the duplicate).
        var loweredAttrs = Dictionary(
            attributeDict.sorted { $0.key < $1.key }.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        for exact in ["xmlUrl", "htmlUrl", "text", "title", "type"] {
            if let value = attributeDict[exact] { loweredAttrs[exact.lowercased()] = value }
        }
        if let rawXMLURL = loweredAttrs["xmlurl"], !rawXMLURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let url = URL(string: rawXMLURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let validated = try? URLValidator.validateFetchURL(url, policy: policy)
            else {
                rejectedCount += 1
                groupStack.append("")
                return
            }

            let canonical = URLValidator.canonicalize(validated)
            guard seenCanonicalURLs.insert(canonical.absoluteString).inserted else {
                duplicateCount += 1
                groupStack.append("")
                return
            }

            let rawTitle = loweredAttrs["title"] ?? loweredAttrs["text"] ?? canonical.host ?? "Untitled Feed"
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let siteURL = loweredAttrs["htmlurl"]
                .flatMap { URL(string: $0) }
                .flatMap { try? URLValidator.validateExternalLinkURL($0) }
            let currentGroup = groupStack.last(where: { !$0.isEmpty }) ?? "General"
            let typeAttr = (loweredAttrs["type"] ?? "").lowercased()
            let provider: SourceProvider
            if typeAttr.contains("atom") {
                provider = .atom
            } else if typeAttr.contains("json") {
                provider = .jsonFeed
            } else {
                provider = .rss
            }

            entries.append(
                OPMLEntry(
                    feedURL: canonical,
                    siteURL: siteURL,
                    title: title.isEmpty ? "Untitled Feed" : title,
                    groupName: currentGroup,
                    provider: provider
                )
            )
            groupStack.append("")
        } else {
            let folderName = (loweredAttrs["title"] ?? loweredAttrs["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            groupStack.append(folderName)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName.lowercased() == "outline", !groupStack.isEmpty {
            groupStack.removeLast()
        }
    }
}
