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
        let image: String?
        let banner_image: String?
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
            var declared = (entry.attachments ?? []).map { att in
                MediaCandidate(
                    url: URL(string: att.url, relativeTo: feedURL)?.absoluteURL,
                    kind: attachmentKind(fromMIME: att.mime_type, url: att.url),
                    altText: att.title
                )
            }
            for raw in [entry.image, entry.banner_image].compactMap({ $0 }) {
                declared.append(MediaCandidate(url: URL(string: raw, relativeTo: feedURL)?.absoluteURL, kind: .image))
            }
            let attachments = buildAttachments(
                itemID: itemID,
                declared: declared,
                thumbnails: [],
                inline: sanitized.images,
                inlineBase: linkURL ?? feedURL
            )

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
            let declared = raw.attachments.map { att in
                MediaCandidate(
                    url: URL(string: att.url.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: feedURL)?.absoluteURL,
                    kind: att.forcedKind ?? attachmentKind(fromMIME: att.mimeType, medium: att.medium, url: att.url),
                    altText: att.altText,
                    width: att.width,
                    height: att.height
                )
            }
            let thumbnails = raw.thumbnails.map { thumb in
                MediaCandidate(
                    url: URL(string: thumb.url.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: feedURL)?.absoluteURL,
                    kind: .image,
                    altText: thumb.altText,
                    width: thumb.width,
                    height: thumb.height
                )
            }
            let attachments = buildAttachments(
                itemID: itemID,
                declared: declared,
                thumbnails: thumbnails,
                inline: sanitized.images,
                inlineBase: linkURL ?? feedURL
            )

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

    /// Kind from the declared MIME type, then Media RSS `medium`, then the file extension.
    static func attachmentKind(fromMIME mime: String?, medium: String? = nil, url: String? = nil) -> AttachmentKind {
        if let lower = mime?.lowercased().trimmingCharacters(in: .whitespaces), !lower.isEmpty {
            if lower.hasPrefix("image/") { return .image }
            if lower.hasPrefix("audio/") { return .audio }
            if lower.hasPrefix("video/") { return .video }
            return .link
        }
        switch medium?.lowercased() {
        case "image": return .image
        case "audio": return .audio
        case "video": return .video
        default: break
        }
        let ext = url.flatMap { URL(string: $0)?.pathExtension.lowercased() } ?? ""
        if ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif"].contains(ext) { return .image }
        if ["mp3", "m4a", "aac", "ogg", "opus", "wav"].contains(ext) { return .audio }
        if ["mp4", "m4v", "mov", "webm"].contains(ext) { return .video }
        return .link
    }

    /// Upper bound on image attachments per item (bounds storage and row work).
    static let maxImagesPerItem = 24

    struct MediaCandidate {
        var url: URL?
        var kind: AttachmentKind
        var altText: String? = nil
        var width: Int? = nil
        var height: Int? = nil
    }

    /// Declared media first (in document order), then Media RSS thumbnails, then inline `<img>`s.
    /// Images must pass `ImageReferencePolicy` (https only, no tracking pixels); other media keep
    /// the external-link rule. Duplicate URLs are dropped. The first thumbnail becomes the first
    /// declared image's `previewURL`; with no declared image, thumbnails become images themselves.
    static func buildAttachments(
        itemID: String,
        declared: [MediaCandidate],
        thumbnails: [MediaCandidate],
        inline: [HTMLImageReference],
        inlineBase: URL?
    ) -> [Attachment] {
        var result: [Attachment] = []
        var seen = Set<String>()
        var imageCount = 0

        func cleaned(_ text: String?) -> String? {
            let trimmed = text.map { HTMLSanitizer.decodeHTMLEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            return (trimmed?.isEmpty ?? true) ? nil : trimmed
        }

        func append(_ candidate: MediaCandidate, url: URL, preview: URL? = nil) {
            guard !seen.contains(url.absoluteString) else { return }
            if candidate.kind == .image {
                guard imageCount < maxImagesPerItem else { return }
                imageCount += 1
            }
            seen.insert(url.absoluteString)
            result.append(Attachment(
                id: ContentHasher.sha256Hex("\(itemID)::\(url.absoluteString)"),
                itemID: itemID,
                mediaURL: url,
                kind: candidate.kind,
                altText: cleaned(candidate.altText),
                previewURL: preview,
                width: candidate.width,
                height: candidate.height
            ))
        }

        let previews = thumbnails.compactMap { ImageReferencePolicy.displayableURL($0.url, width: $0.width, height: $0.height) }
        var previewUsed = false
        for candidate in declared {
            if candidate.kind == .image {
                guard let url = ImageReferencePolicy.displayableURL(candidate.url, width: candidate.width, height: candidate.height) else { continue }
                var preview: URL?
                if !previewUsed, let first = previews.first, first != url {
                    preview = first
                    previewUsed = true
                }
                append(candidate, url: url, preview: preview)
            } else {
                guard let url = candidate.url, let safe = try? URLValidator.validateExternalLinkURL(url) else { continue }
                append(candidate, url: safe)
            }
        }
        if !result.contains(where: { $0.kind == .image }) {
            for (candidate, url) in zip(thumbnails.filter { ImageReferencePolicy.displayableURL($0.url, width: $0.width, height: $0.height) != nil }, previews) {
                append(candidate, url: url)
            }
        }
        for reference in inline {
            guard let url = reference.displayableURL(relativeTo: inlineBase) else { continue }
            append(
                MediaCandidate(url: url, kind: .image, altText: reference.altText, width: reference.width, height: reference.height),
                url: url
            )
        }
        return result
    }
}

private final class XMLFeedParserDelegate: NSObject, XMLParserDelegate {
    enum Format { case unknown, rss, atom }

    struct RawAttachment {
        let url: String
        let mimeType: String?
        var altText: String?
        var medium: String? = nil
        var width: Int? = nil
        var height: Int? = nil
        var forcedKind: AttachmentKind? = nil
    }

    static let mediaRSSNamespace = "http://search.yahoo.com/mrss"
    static let iTunesNamespace = "http://www.itunes.com/dtds/podcast-1.0.dtd"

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
        var thumbnails: [RawAttachment] = []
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
    /// Index in `currentEntry.attachments` of the open `media:content`, for its `media:description`.
    private var openMediaContent: Int?
    private var inMediaGroup = false
    private var mediaGroupHasImage = false
    private var mediaGroupAltText: String?

    private static func isMediaRSS(_ namespaceURI: String?, _ qualified: String) -> Bool {
        if let namespaceURI, namespaceURI.lowercased().hasPrefix(mediaRSSNamespace) { return true }
        return qualified.hasPrefix("media:")
    }

    private static func isITunes(_ namespaceURI: String?, _ qualified: String) -> Bool {
        namespaceURI?.lowercased() == iTunesNamespace || qualified.hasPrefix("itunes:")
    }

    private static func dimension(_ raw: String?) -> Int? {
        raw.flatMap { HTMLSanitizer.pixelDimension($0) }
    }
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

        guard currentEntry != nil else { return }
        let isMedia = Self.isMediaRSS(namespaceURI, qualified)
        if local == "enclosure" && !isMedia {
            if let url = attributeDict["url"], !url.isEmpty {
                currentEntry?.attachments.append(
                    RawAttachment(url: url, mimeType: attributeDict["type"], altText: attributeDict["title"])
                )
            }
        } else if isMedia && local == "group" {
            inMediaGroup = true
            mediaGroupHasImage = false
            mediaGroupAltText = nil
        } else if isMedia && local == "content" {
            guard let url = attributeDict["url"], !url.isEmpty else { return }
            let attachment = RawAttachment(
                url: url,
                mimeType: attributeDict["type"],
                altText: nil,
                medium: attributeDict["medium"],
                width: Self.dimension(attributeDict["width"]),
                height: Self.dimension(attributeDict["height"])
            )
            let isImage = SyndicationParser.attachmentKind(fromMIME: attachment.mimeType, medium: attachment.medium, url: url) == .image
            // A group holds renditions of one item: keep only its first image.
            if inMediaGroup && isImage {
                if mediaGroupHasImage { return }
                mediaGroupHasImage = true
            }
            currentEntry?.attachments.append(attachment)
            openMediaContent = (currentEntry?.attachments.count ?? 1) - 1
        } else if isMedia && local == "thumbnail" {
            if let url = attributeDict["url"], !url.isEmpty {
                currentEntry?.thumbnails.append(RawAttachment(
                    url: url,
                    mimeType: nil,
                    altText: nil,
                    width: Self.dimension(attributeDict["width"]),
                    height: Self.dimension(attributeDict["height"])
                ))
            }
        } else if Self.isITunes(namespaceURI, qualified) && local == "image" {
            if let href = attributeDict["href"], !href.isEmpty {
                currentEntry?.attachments.append(RawAttachment(url: href, mimeType: nil, altText: nil, forcedKind: .image))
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

        if currentEntry != nil && Self.isMediaRSS(namespaceURI, qualified) {
            switch local {
            case "description", "title":
                // Alt text: the open media:content's own text, else the group's (description wins).
                if !value.isEmpty {
                    if let index = openMediaContent, var entry = currentEntry, index < entry.attachments.count {
                        if entry.attachments[index].altText == nil || local == "description" {
                            entry.attachments[index].altText = value
                        }
                        currentEntry = entry
                    } else if inMediaGroup, mediaGroupAltText == nil || local == "description" {
                        mediaGroupAltText = value
                    }
                }
            case "content":
                openMediaContent = nil
            case "group":
                if let alt = mediaGroupAltText, var entry = currentEntry {
                    for index in entry.attachments.indices where entry.attachments[index].altText == nil {
                        entry.attachments[index].altText = alt
                    }
                    currentEntry = entry
                }
                inMediaGroup = false
                mediaGroupAltText = nil
            default:
                break
            }
            if !elementStack.isEmpty { elementStack.removeLast() }
            currentText = ""
            return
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
