import Foundation
import GwydionCore

public struct ParsedFeed: Sendable, Equatable {
    public let title: String?
    public let siteURL: URL?
    public let provider: SourceProvider
    public let items: [FeedItem]
    public let warnings: [String]

    public init(
        title: String?,
        siteURL: URL?,
        provider: SourceProvider,
        items: [FeedItem],
        warnings: [String] = []
    ) {
        self.title = title
        self.siteURL = siteURL
        self.provider = provider
        self.items = items
        self.warnings = warnings
    }
}

public enum FeedDateParser {
    // Formatters are expensive to create; build each configuration once. Each formatter keeps one
    // fixed configuration and is never mutated after creation; Apple documents (ISO8601)DateFormatter
    // as thread-safe for parsing under that condition, which is why `nonisolated(unsafe)` is sound.
    nonisolated(unsafe) private static let isoFractional = iso([.withInternetDateTime, .withFractionalSeconds])
    nonisolated(unsafe) private static let isoInternet = iso([.withInternetDateTime])
    nonisolated(unsafe) private static let isoDateOnly = iso([.withFullDate])
    private static let rfcFormatters: [DateFormatter] = [
        "EEE, dd MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z",
        "dd MMM yyyy HH:mm:ss zzz",
        "EEE, dd MMM yyyy HH:mm Z",
        "yyyy-MM-dd HH:mm:ss Z",
        "yyyy-MM-dd HH:mm:ss",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }

    private static func iso(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }

    public static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let d = isoFractional.date(from: raw) { return d }
        if let d = isoInternet.date(from: raw) { return d }
        for formatter in rfcFormatters {
            if let d = formatter.date(from: raw) { return d }
        }
        // Date-only values last: `.withFullDate` also accepts a longer string's date prefix and
        // would silently drop its time of day.
        if raw.count == 10, let d = isoDateOnly.date(from: raw) { return d }
        return nil
    }
}

public enum SyndicationParser {
    public static func parse(
        data: Data,
        sourceID: String,
        feedURL: URL,
        ingestedAt: Date,
        maxItems: Int = 200
    ) throws -> ParsedFeed {
        let trimmed = data.drop(while: { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
        if trimmed.first == UInt8(ascii: "{") {
            return try parseJSONFeed(
                data: data,
                sourceID: sourceID,
                feedURL: feedURL,
                ingestedAt: ingestedAt,
                maxItems: maxItems
            )
        }
        return try parseXMLFeed(
            data: data,
            sourceID: sourceID,
            feedURL: feedURL,
            ingestedAt: ingestedAt,
            maxItems: maxItems
        )
    }

    // MARK: - JSON Feed 1.0 / 1.1

    private struct JSONFeedDocument: Decodable {
        let version: String
        let title: String?
        let home_page_url: String?
        let items: [JSONFeedEntry]?
    }

    private struct JSONFeedAuthor: Decodable {
        let name: String?
    }

    private struct JSONFeedAttachment: Decodable {
        let url: String
        let mime_type: String?
        let title: String?
    }

    /// JSON Feed requires `id` to be a string, but some publishers emit numbers; accept both and
    /// coerce to a string rather than rejecting the whole feed.
    private struct LenientID: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                value = string
            } else if let integer = try? container.decode(Int64.self) {
                value = String(integer)
            } else {
                value = String(try container.decode(Double.self))
            }
        }
    }

    private struct JSONFeedEntry: Decodable {
        let id: LenientID?
        let url: String?
        let external_url: String?
        let title: String?
        let content_html: String?
        let content_text: String?
        let summary: String?
        let date_published: String?
        let date_modified: String?
        let author: JSONFeedAuthor?
        let authors: [JSONFeedAuthor]?
        let language: String?
        let attachments: [JSONFeedAttachment]?
    }

    private static func parseJSONFeed(
        data: Data,
        sourceID: String,
        feedURL: URL,
        ingestedAt: Date,
        maxItems: Int
    ) throws -> ParsedFeed {
        let doc: JSONFeedDocument
        do {
            doc = try JSONDecoder().decode(JSONFeedDocument.self, from: data)
        } catch {
            throw GwydionError.malformed(String(localized: "Invalid JSON Feed payload: \(error.localizedDescription)", bundle: .module))
        }
        guard doc.version.lowercased().contains("jsonfeed.org/version/") else {
            throw GwydionError.malformed(String(localized: "Unsupported JSON Feed version '\(doc.version)'.", bundle: .module))
        }

        var warnings: [String] = []
        var items: [FeedItem] = []

        for entry in (doc.items ?? []).prefix(maxItems) {
            let linkURL = (entry.url ?? entry.external_url)
                .flatMap { URL(string: $0, relativeTo: feedURL)?.absoluteURL }
                .flatMap { try? URLValidator.validateExternalLinkURL($0) }
                .map(URLValidator.canonicalize)

            let rawBody = entry.content_html ?? entry.content_text ?? entry.summary ?? ""
            let sanitized = HTMLSanitizer.sanitize(rawBody)
            let title = (entry.title?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : HTMLSanitizer.decodeHTMLEntities($0) }
                ?? sanitized.summary.prefix(80).description

            let externalID = entry.id?.value
                ?? linkURL?.absoluteString
                ?? ContentHasher.sha256Hex("\(title)|\(sanitized.plainText)")

            let parsedDate = FeedDateParser.parse(entry.date_published ?? entry.date_modified)
            let fallback = parsedDate == nil
            if fallback && (entry.date_published != nil || entry.date_modified != nil) {
                warnings.append("Fallback date used for item '\(title)'.")
            }

            let authorName = entry.authors?.compactMap(\.name).first ?? entry.author?.name
            let itemID = ContentHasher.stableItemID(sourceID: sourceID, externalID: externalID)
            let attachments = (entry.attachments ?? []).compactMap { att -> Attachment? in
                guard let url = URL(string: att.url, relativeTo: feedURL)?.absoluteURL,
                      let safeURL = try? URLValidator.validateExternalLinkURL(url)
                else { return nil }
                let kind = attachmentKind(fromMIME: att.mime_type)
                let attID = ContentHasher.sha256Hex("\(itemID)::\(safeURL.absoluteString)")
                return Attachment(id: attID, itemID: itemID, mediaURL: safeURL, kind: kind, altText: att.title)
            }

            let contentHash = ContentHasher.sha256Hex("\(title)\n\(sanitized.plainText)")
            let summaryText: String
            if let rawSummary = entry.summary, !rawSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                summaryText = HTMLSanitizer.sanitize(rawSummary).summary
            } else {
                summaryText = sanitized.summary
            }

            items.append(
                FeedItem(
                    id: itemID,
                    sourceID: sourceID,
                    externalID: externalID,
                    canonicalURL: linkURL,
                    author: authorName,
                    publishedAt: parsedDate ?? ingestedAt,
                    publishedAtFallback: fallback,
                    ingestedAt: ingestedAt,
                    updatedAt: FeedDateParser.parse(entry.date_modified),
                    title: title.isEmpty ? "Untitled" : title,
                    summary: summaryText,
                    sanitizedBody: sanitized.plainText,
                    contentHash: contentHash,
                    hasRemoteMedia: sanitized.hasRemoteMedia || !attachments.isEmpty,
                    isLikelyPartial: sanitized.isLikelyPartial,
                    language: entry.language,
                    attachments: attachments
                )
            )
        }

        let siteURL = doc.home_page_url
            .flatMap { URL(string: $0) }
            .flatMap { try? URLValidator.validateExternalLinkURL($0) }

        return ParsedFeed(
            title: doc.title,
            siteURL: siteURL,
            provider: .jsonFeed,
            items: items,
            warnings: warnings
        )
    }

    // MARK: - RSS 2.0 & Atom 1.0 (XXE-safe)

    private static func parseXMLFeed(
        data: Data,
        sourceID: String,
        feedURL: URL,
        ingestedAt: Date,
        maxItems: Int
    ) throws -> ParsedFeed {
        // Reject explicit DOCTYPE ENTITY declarations defensively in addition to disabling external entities.
        if XMLSafety.declaresEntities(data) {
            throw GwydionError.malformed(String(localized: "XML entity declarations (<!ENTITY>) are rejected for security.", bundle: .module))
        }

        let delegate = XMLFeedParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate

        guard parser.parse(), delegate.format != .unknown else {
            let reason = parser.parserError?.localizedDescription ?? String(localized: "Unrecognized XML syndication document.", bundle: .module)
            throw GwydionError.malformed(reason)
        }

        var warnings: [String] = []
        var items: [FeedItem] = []

        for raw in delegate.entries.prefix(maxItems) {
            let linkURL = raw.link
                .flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: feedURL)?.absoluteURL }
                .flatMap { try? URLValidator.validateExternalLinkURL($0) }
                .map(URLValidator.canonicalize)

            let bodySource = !raw.content.isEmpty ? raw.content : raw.summary
            let sanitized = HTMLSanitizer.sanitize(bodySource)
            let summarySanitized = raw.summary.isEmpty ? sanitized : HTMLSanitizer.sanitize(raw.summary)

            let cleanTitle = HTMLSanitizer.decodeHTMLEntities(raw.title.trimmingCharacters(in: .whitespacesAndNewlines))
            let title = cleanTitle.isEmpty ? String(sanitized.summary.prefix(80)) : cleanTitle

            let externalID: String
            let trimmedGUID = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedGUID.isEmpty {
                externalID = trimmedGUID
            } else if let linkURL {
                externalID = linkURL.absoluteString
            } else {
                externalID = ContentHasher.sha256Hex("\(title)|\(sanitized.plainText)")
            }

            let parsedDate = FeedDateParser.parse(raw.publishedRaw ?? raw.updatedRaw)
            let fallback = parsedDate == nil
            if fallback && (raw.publishedRaw != nil || raw.updatedRaw != nil) {
                warnings.append("Unparseable timestamp fallback used for '\(title)'.")
            }

            let itemID = ContentHasher.stableItemID(sourceID: sourceID, externalID: externalID)
            let attachments = raw.attachments.compactMap { att -> Attachment? in
                guard let url = URL(string: att.url, relativeTo: feedURL)?.absoluteURL,
                      let safeURL = try? URLValidator.validateExternalLinkURL(url)
                else { return nil }
                let attID = ContentHasher.sha256Hex("\(itemID)::\(safeURL.absoluteString)")
                return Attachment(
                    id: attID,
                    itemID: itemID,
                    mediaURL: safeURL,
                    kind: attachmentKind(fromMIME: att.mimeType),
                    altText: att.altText
                )
            }

            let author = raw.author.trimmingCharacters(in: .whitespacesAndNewlines)
            let contentHash = ContentHasher.sha256Hex("\(title)\n\(sanitized.plainText)")

            items.append(
                FeedItem(
                    id: itemID,
                    sourceID: sourceID,
                    externalID: externalID,
                    canonicalURL: linkURL,
                    author: author.isEmpty ? nil : HTMLSanitizer.decodeHTMLEntities(author),
                    publishedAt: parsedDate ?? ingestedAt,
                    publishedAtFallback: fallback,
                    ingestedAt: ingestedAt,
                    updatedAt: FeedDateParser.parse(raw.updatedRaw),
                    title: title.isEmpty ? "Untitled" : title,
                    summary: summarySanitized.summary,
                    sanitizedBody: sanitized.plainText,
                    contentHash: contentHash,
                    hasRemoteMedia: sanitized.hasRemoteMedia || !attachments.isEmpty,
                    isLikelyPartial: sanitized.isLikelyPartial,
                    attachments: attachments
                )
            )
        }

        let siteURL = delegate.feedSiteURL
            .flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: feedURL)?.absoluteURL }
            .flatMap { try? URLValidator.validateExternalLinkURL($0) }

        let feedTitle = delegate.feedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedFeed(
            title: feedTitle.isEmpty ? nil : HTMLSanitizer.decodeHTMLEntities(feedTitle),
            siteURL: siteURL,
            provider: delegate.format == .atom ? .atom : .rss,
            items: items,
            warnings: warnings
        )
    }

    private static func attachmentKind(fromMIME mime: String?) -> AttachmentKind {
        guard let lower = mime?.lowercased() else { return .link }
        if lower.hasPrefix("image/") { return .image }
        if lower.hasPrefix("audio/") { return .audio }
        if lower.hasPrefix("video/") { return .video }
        return .link
    }
}

private final class XMLFeedParserDelegate: NSObject, XMLParserDelegate {
    enum Format { case unknown, rss, atom }

    struct RawAttachment {
        let url: String
        let mimeType: String?
        let altText: String?
    }

    struct RawEntry {
        var id = ""
        var title = ""
        var link: String?
        var linkIsAlternate = false
        var author = ""
        var summary = ""
        var content = ""
        var publishedRaw: String?
        var updatedRaw: String?
        var attachments: [RawAttachment] = []
    }

    var format: Format = .unknown
    var feedTitle = ""
    var feedSiteURL: String?
    var entries: [RawEntry] = []

    private var elementStack: [String] = []
    private var currentEntry: RawEntry?
    private var currentText = ""
    private var inAuthor = false
    /// > 0 while inside an Atom `type="xhtml"` text construct: child markup is accumulated as
    /// text (re-serialized as tags) instead of resetting `currentText` per child element.
    private var xhtmlDepth = 0

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.lowercased()
        let qualified = (qName ?? elementName).lowercased()

        if xhtmlDepth > 0 {
            xhtmlDepth += 1
            currentText += "<\(local)>"
            return
        }

        elementStack.append(local)
        currentText = ""

        if format == .atom && currentEntry != nil && (local == "content" || local == "summary")
            && attributeDict["type"]?.lowercased() == "xhtml"
        {
            xhtmlDepth = 1
            return
        }

        if format == .unknown {
            if local == "rss" || local == "rdf" {
                format = .rss
            } else if local == "feed" {
                format = .atom
            }
        }

        if (format == .rss && local == "item") || (format == .atom && local == "entry") {
            currentEntry = RawEntry()
            return
        }

        if local == "author" {
            inAuthor = true
        }

        if format == .atom && local == "link" {
            let rel = (attributeDict["rel"] ?? "alternate").lowercased()
            if let href = attributeDict["href"], !href.isEmpty {
                if currentEntry != nil {
                    if rel == "enclosure" {
                        currentEntry?.attachments.append(
                            RawAttachment(url: href, mimeType: attributeDict["type"], altText: attributeDict["title"])
                        )
                    } else if rel == "alternate" {
                        // The first alternate link wins over any other relation seen earlier.
                        if currentEntry?.linkIsAlternate != true {
                            currentEntry?.link = href
                            currentEntry?.linkIsAlternate = true
                        }
                    } else if currentEntry?.link == nil {
                        currentEntry?.link = href
                    }
                } else if rel == "alternate" || feedSiteURL == nil {
                    feedSiteURL = href
                }
            }
        }

        if currentEntry != nil && (local == "enclosure" || qualified == "media:content") {
            if let url = attributeDict["url"], !url.isEmpty {
                currentEntry?.attachments.append(
                    RawAttachment(url: url, mimeType: attributeDict["type"], altText: attributeDict["title"])
                )
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let str = String(data: CDATABlock, encoding: .utf8) {
            currentText += str
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.lowercased()
        let qualified = (qName ?? elementName).lowercased()

        if xhtmlDepth > 1 {
            xhtmlDepth -= 1
            currentText += "</\(local)>"
            return
        }
        xhtmlDepth = 0

        let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if local == "author" {
            if currentEntry != nil && !value.isEmpty && currentEntry?.author.isEmpty == true {
                currentEntry?.author = value
            }
            inAuthor = false
        }

        if var entry = currentEntry {
            if (format == .rss && local == "item") || (format == .atom && local == "entry") {
                entries.append(entry)
                currentEntry = nil
            } else {
                switch local {
                case "title":
                    if entry.title.isEmpty { entry.title = value }
                case "guid", "id":
                    if entry.id.isEmpty { entry.id = value }
                case "link":
                    if format == .rss && !value.isEmpty && entry.link == nil {
                        entry.link = value
                    }
                case "pubdate", "published", "date":
                    if entry.publishedRaw == nil && !value.isEmpty { entry.publishedRaw = value }
                case "updated":
                    if entry.updatedRaw == nil && !value.isEmpty { entry.updatedRaw = value }
                case "creator":
                    if !value.isEmpty { entry.author = value }
                case "name":
                    if inAuthor && !value.isEmpty { entry.author = value }
                case "description", "summary":
                    if entry.summary.isEmpty { entry.summary = value }
                case "encoded", "content":
                    if qualified == "content:encoded" || local == "content" {
                        if entry.content.isEmpty { entry.content = value }
                    }
                default:
                    break
                }
                currentEntry = entry
            }
        } else {
            // Feed-level metadata (not inside an item/entry).
            if local == "title" && feedTitle.isEmpty {
                feedTitle = value
            } else if format == .rss && local == "link" && feedSiteURL == nil && !value.isEmpty {
                feedSiteURL = value
            }
        }

        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        currentText = ""
    }
}
