import Foundation

public enum SourceProvider: String, Sendable, Codable, CaseIterable {
    case rss
    case atom
    case jsonFeed
    case demo
    case mastodon
    case bluesky

    public var displayName: String {
        switch self {
        case .rss: return "RSS"
        case .atom: return "Atom"
        case .jsonFeed: return "JSON Feed"
        case .demo: return "Demo Feed"
        case .mastodon: return "Mastodon"
        case .bluesky: return "Bluesky"
        }
    }

    /// Social providers are read through an authorized account, not a public feed URL.
    public var requiresAccount: Bool {
        self == .mastodon || self == .bluesky
    }
}

public enum SourceHealth: String, Sendable, Codable, Equatable {
    case healthy
    case stale
    case rateLimited
    case unauthorized
    case failed
}

public struct ConnectorCapabilities: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let readTimeline = ConnectorCapabilities(rawValue: 1 << 0)
    public static let readPublicItem = ConnectorCapabilities(rawValue: 1 << 1)
    public static let media = ConnectorCapabilities(rawValue: 1 << 2)
    public static let search = ConnectorCapabilities(rawValue: 1 << 3)
    public static let pagination = ConnectorCapabilities(rawValue: 1 << 4)
    public static let auth = ConnectorCapabilities(rawValue: 1 << 5)
    public static let deletionReconciliation = ConnectorCapabilities(rawValue: 1 << 6)
    public static let write = ConnectorCapabilities(rawValue: 1 << 7)
    public static let embed = ConnectorCapabilities(rawValue: 1 << 8)

    /// What the Phase 1 open-feed connector actually does: read the feed document. Attachments are
    /// parsed as metadata; the connector itself never fetches remote media (the app's separate,
    /// user-controllable image pipeline may, issue #16), and feeds are not paged.
    public static let openFeedDefault: ConnectorCapabilities = [.readTimeline]

    public var labels: [String] {
        var result: [String] = []
        if contains(.readTimeline) { result.append("Read Timeline") }
        if contains(.readPublicItem) { result.append("Read Item") }
        if contains(.media) { result.append("Media") }
        if contains(.search) { result.append("Search") }
        if contains(.pagination) { result.append("Pagination") }
        if contains(.auth) { result.append("Auth") }
        if contains(.deletionReconciliation) { result.append("Deletion Sync") }
        if contains(.write) { result.append("Write") }
        if contains(.embed) { result.append("Embed") }
        return result
    }
}

public struct Source: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public var accountID: String?
    public var feedURL: URL
    public var siteURL: URL?
    public var title: String
    public var groupName: String
    public var provider: SourceProvider
    public var isPaused: Bool
    public var health: SourceHealth
    public var lastFetchedAt: Date?
    public var lastErrorMessage: String?
    public var capabilities: ConnectorCapabilities

    public init(
        id: String,
        accountID: String? = nil,
        feedURL: URL,
        siteURL: URL? = nil,
        title: String,
        groupName: String = "General",
        provider: SourceProvider = .rss,
        isPaused: Bool = false,
        health: SourceHealth = .healthy,
        lastFetchedAt: Date? = nil,
        lastErrorMessage: String? = nil,
        capabilities: ConnectorCapabilities = .openFeedDefault
    ) {
        self.id = id
        self.accountID = accountID
        self.feedURL = feedURL
        self.siteURL = siteURL
        self.title = title
        self.groupName = groupName
        self.provider = provider
        self.isPaused = isPaused
        self.health = health
        self.lastFetchedAt = lastFetchedAt
        self.lastErrorMessage = lastErrorMessage
        self.capabilities = capabilities
    }
}

public enum AttachmentKind: String, Sendable, Codable, Equatable {
    case image
    case audio
    case video
    case link
}

public struct Attachment: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let itemID: String
    public let mediaURL: URL
    public let kind: AttachmentKind
    public let altText: String?
    /// A smaller rendition of the same media declared by the source (Media RSS `media:thumbnail`,
    /// Mastodon `preview_url`, Bluesky `thumb`). Rows should prefer it; see `thumbnailSourceURL`.
    public let previewURL: URL?
    /// Declared dimensions as the source states them. Use them only for an aspect ratio: Bluesky
    /// reports an approximate ratio, not pixels, and feeds may lie. `nil` when not declared.
    public let width: Int?
    public let height: Int?
    /// The MIME type the source declares (`video/mp4`, `audio/mpeg`), never sniffed. `nil` when not declared.
    public let mimeType: String?
    /// Running time in seconds as the source declares it (Media RSS `duration`, JSON Feed
    /// `duration_in_seconds`, `itunes:duration`, Mastodon `meta.original.duration`). Display only.
    /// Always within `Attachment.durationRange`; anything else (zero, negative, infinite, a week or more) is `nil`.
    public let durationSeconds: Double?
    /// A short silent clip the source presents like an animated GIF (Mastodon `gifv`, Bluesky video with
    /// `presentation: "gif"`): once tapped it loops, muted, without the full player controls. Video only.
    public let loops: Bool

    /// Declared durations the app accepts: more than zero and at most seven days. Feeds have declared absurd values
    /// (`1e20`), which would overflow `Duration` when formatted.
    public static let durationRange: ClosedRange<Double> = Double.leastNonzeroMagnitude...(7 * 24 * 60 * 60)

    /// The duration when it is finite and within `durationRange`, otherwise `nil`.
    public static func validDuration(_ seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, durationRange.contains(seconds) else { return nil }
        return seconds
    }

    public init(
        id: String,
        itemID: String,
        mediaURL: URL,
        kind: AttachmentKind = .image,
        altText: String? = nil,
        previewURL: URL? = nil,
        width: Int? = nil,
        height: Int? = nil,
        mimeType: String? = nil,
        durationSeconds: Double? = nil,
        loops: Bool = false
    ) {
        self.id = id
        self.itemID = itemID
        self.mediaURL = mediaURL
        self.kind = kind
        self.altText = altText
        self.previewURL = previewURL
        self.width = width
        self.height = height
        self.mimeType = mimeType
        self.durationSeconds = Self.validDuration(durationSeconds)
        self.loops = kind == .video && loops
    }

    private enum CodingKeys: String, CodingKey {
        case id, itemID, mediaURL, kind, altText, previewURL, width, height, mimeType, durationSeconds, loops
    }

    /// Decodes through `init` so the same rules apply (duration range, `loops` only on video); fields added later
    /// are optional.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decode(String.self, forKey: .id),
            itemID: container.decode(String.self, forKey: .itemID),
            mediaURL: container.decode(URL.self, forKey: .mediaURL),
            kind: container.decode(AttachmentKind.self, forKey: .kind),
            altText: container.decodeIfPresent(String.self, forKey: .altText),
            previewURL: container.decodeIfPresent(URL.self, forKey: .previewURL),
            width: container.decodeIfPresent(Int.self, forKey: .width),
            height: container.decodeIfPresent(Int.self, forKey: .height),
            mimeType: container.decodeIfPresent(String.self, forKey: .mimeType),
            durationSeconds: container.decodeIfPresent(Double.self, forKey: .durationSeconds),
            loops: container.decodeIfPresent(Bool.self, forKey: .loops) ?? false
        )
    }

    /// The URL a small thumbnail should be loaded from: the declared preview when there is one.
    /// For video and audio there is no image without a preview; use `posterImage` instead.
    public var thumbnailSourceURL: URL { previewURL ?? mediaURL }

    /// For video (and audio with artwork): the poster as an image attachment, so it loads through the image
    /// pipeline like any other image and keeps the media's alt text. `nil` for images and for media without one.
    public var posterImage: Attachment? {
        guard kind == .video || kind == .audio, let previewURL else { return nil }
        return Attachment(
            id: id + "#poster",
            itemID: itemID,
            mediaURL: previewURL,
            kind: .image,
            altText: altText,
            width: width,
            height: height
        )
    }

    /// Width divided by height when both are declared and positive.
    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

public struct FeedItem: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let sourceID: String
    public let externalID: String
    public let canonicalURL: URL?
    public let author: String?
    public let publishedAt: Date
    public let publishedAtFallback: Bool
    public let ingestedAt: Date
    public let updatedAt: Date?
    public let title: String
    public let summary: String
    public let sanitizedBody: String
    public let contentHash: String
    public let hasRemoteMedia: Bool
    public let isLikelyPartial: Bool
    public let contentWarning: String?
    public let language: String?
    /// Provenance beyond the author, e.g. "Boosted by Alice (@alice@example.social)". Never used for ranking.
    public let attribution: String?
    /// The item re-shares another author's post (Mastodon reblog, Bluesky `reasonRepost`). Set by
    /// connectors from the provider's structured data, never inferred from text.
    public let isRepost: Bool
    /// The item is a reply to another post (Mastodon `in_reply_to_id`, Bluesky record `reply`).
    public let isReply: Bool
    public let attachments: [Attachment]

    /// The first image attachment, in source order: the item's lead image for rows and the reader.
    public var primaryImage: Attachment? {
        attachments.first { $0.kind == .image }
    }

    public var imageAttachments: [Attachment] {
        attachments.filter { $0.kind == .image }
    }

    public var videoAttachments: [Attachment] {
        attachments.filter { $0.kind == .video }
    }

    public var audioAttachments: [Attachment] {
        attachments.filter { $0.kind == .audio }
    }

    /// The item's lead visual for cards and immersive pages: its first image or video, in source order.
    public var leadVisual: Attachment? {
        attachments.first { $0.kind == .image || $0.kind == .video }
    }

    public init(
        id: String,
        sourceID: String,
        externalID: String,
        canonicalURL: URL? = nil,
        author: String? = nil,
        publishedAt: Date,
        publishedAtFallback: Bool = false,
        ingestedAt: Date,
        updatedAt: Date? = nil,
        title: String,
        summary: String,
        sanitizedBody: String,
        contentHash: String,
        hasRemoteMedia: Bool = false,
        isLikelyPartial: Bool = false,
        contentWarning: String? = nil,
        language: String? = nil,
        attribution: String? = nil,
        isRepost: Bool = false,
        isReply: Bool = false,
        attachments: [Attachment] = []
    ) {
        self.id = id
        self.sourceID = sourceID
        self.externalID = externalID
        self.canonicalURL = canonicalURL
        self.author = author
        self.publishedAt = publishedAt
        self.publishedAtFallback = publishedAtFallback
        self.ingestedAt = ingestedAt
        self.updatedAt = updatedAt
        self.title = title
        self.summary = summary
        self.sanitizedBody = sanitizedBody
        self.contentHash = contentHash
        self.hasRemoteMedia = hasRemoteMedia
        self.isLikelyPartial = isLikelyPartial
        self.contentWarning = contentWarning
        self.language = language
        self.attribution = attribution
        self.isRepost = isRepost
        self.isReply = isReply
        self.attachments = attachments
    }
}

public struct FetchCursor: Sendable, Codable, Equatable {
    public let sourceID: String
    public var opaqueCursor: String?
    public var etag: String?
    public var lastModified: String?
    public var retryAfter: Date?

    public init(
        sourceID: String,
        opaqueCursor: String? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        retryAfter: Date? = nil
    ) {
        self.sourceID = sourceID
        self.opaqueCursor = opaqueCursor
        self.etag = etag
        self.lastModified = lastModified
        self.retryAfter = retryAfter
    }
}

public struct ItemState: Sendable, Codable, Equatable {
    public let itemID: String
    public var readAt: Date?
    public var savedAt: Date?
    public var skippedAt: Date?
    public var userOverride: Bool

    public init(
        itemID: String,
        readAt: Date? = nil,
        savedAt: Date? = nil,
        skippedAt: Date? = nil,
        userOverride: Bool = false
    ) {
        self.itemID = itemID
        self.readAt = readAt
        self.savedAt = savedAt
        self.skippedAt = skippedAt
        self.userOverride = userOverride
    }

    public var isHandled: Bool {
        readAt != nil || skippedAt != nil
    }
}

public enum FilterAction: String, Sendable, Codable, Equatable {
    case none
    case label
    case collapse
    case moveToFiltered
}

public struct FilterRule: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public var keyword: String
    public var action: FilterAction
    public var isEnabled: Bool

    public init(
        id: String,
        keyword: String,
        action: FilterAction = .moveToFiltered,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.keyword = keyword
        self.action = action
        self.isEnabled = isEnabled
    }
}

public struct FilterDecision: Sendable, Codable, Equatable {
    public let itemID: String
    public let ruleID: String
    public let category: String
    public let action: FilterAction
    public let explanation: String
    public let policyVersion: String

    public init(
        itemID: String,
        ruleID: String,
        category: String,
        action: FilterAction,
        explanation: String,
        policyVersion: String = "deterministic-v1"
    ) {
        self.itemID = itemID
        self.ruleID = ruleID
        self.category = category
        self.action = action
        self.explanation = explanation
        self.policyVersion = policyVersion
    }
}

public enum EditionStatus: String, Sendable, Codable, Equatable {
    case active
    case completed
    /// Replaced by a newer edition before every entry was handled. Never deleted, never
    /// silently marked complete: unhandled items stay unread and are eligible again.
    case superseded
}

public struct Edition: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let createdAt: Date
    public let cutoffAt: Date
    public let timezoneIdentifier: String
    public var status: EditionStatus
    public let policyVersion: String
    public let omittedCount: Int

    public init(
        id: String,
        title: String,
        createdAt: Date,
        cutoffAt: Date,
        timezoneIdentifier: String,
        status: EditionStatus = .active,
        policyVersion: String = "edition-v1",
        omittedCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.cutoffAt = cutoffAt
        self.timezoneIdentifier = timezoneIdentifier
        self.status = status
        self.policyVersion = policyVersion
        self.omittedCount = omittedCount
    }
}

public enum EditionEntryState: String, Sendable, Codable, Equatable {
    case unread
    case read
    case skipped
}

public struct EditionEntry: Sendable, Codable, Identifiable, Equatable {
    public var id: String { "\(editionID)::\(itemID)" }
    public let editionID: String
    public let itemID: String
    public let position: Int
    public var completionState: EditionEntryState
    public var isFiltered: Bool
    /// Stored `FilterReason` (see `FilterReason.storedValue`), or `nil` when no rule matched.
    public var filterExplanation: String?
    /// The action of the rule that produced `filterExplanation`, so the UI can tell a label from a
    /// collapsed entry. `nil` when no rule matched or for editions saved before migration v5.
    public var filterAction: FilterAction?

    public init(
        editionID: String,
        itemID: String,
        position: Int,
        completionState: EditionEntryState = .unread,
        isFiltered: Bool = false,
        filterExplanation: String? = nil,
        filterAction: FilterAction? = nil
    ) {
        self.editionID = editionID
        self.itemID = itemID
        self.position = position
        self.completionState = completionState
        self.isFiltered = isFiltered
        self.filterExplanation = filterExplanation
        self.filterAction = filterAction
    }
}

public struct EditionSnapshot: Sendable, Equatable {
    public var edition: Edition
    public var entries: [EditionEntry]

    public init(edition: Edition, entries: [EditionEntry]) {
        self.edition = edition
        self.entries = entries
    }

    public var visibleEntries: [EditionEntry] {
        entries.filter { !$0.isFiltered }
    }

    public var filteredEntries: [EditionEntry] {
        entries.filter { $0.isFiltered }
    }

    public var handledVisibleCount: Int {
        visibleEntries.filter { $0.completionState != .unread }.count
    }

    public var isReadyToComplete: Bool {
        visibleEntries.allSatisfy { $0.completionState != .unread }
    }
}

public struct Bookmark: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let itemID: String?
    public let url: URL
    public var title: String
    public var sourceTitle: String
    public var tags: [String]
    public var notes: String
    public let savedAt: Date
    public var excerpt: String

    public init(
        id: String,
        itemID: String? = nil,
        url: URL,
        title: String,
        sourceTitle: String,
        tags: [String] = [],
        notes: String = "",
        savedAt: Date,
        excerpt: String = ""
    ) {
        self.id = id
        self.itemID = itemID
        self.url = url
        self.title = title
        self.sourceTitle = sourceTitle
        self.tags = tags
        self.notes = notes
        self.savedAt = savedAt
        self.excerpt = excerpt
    }
}

public struct SearchQuery: Sendable, Equatable {
    public var text: String
    public var sourceID: String?
    public var fromDate: Date?
    public var toDate: Date?
    public var limit: Int
    public var offset: Int

    public init(
        text: String,
        sourceID: String? = nil,
        fromDate: Date? = nil,
        toDate: Date? = nil,
        limit: Int = 50,
        offset: Int = 0
    ) {
        self.text = text
        self.sourceID = sourceID
        self.fromDate = fromDate
        self.toDate = toDate
        self.limit = limit
        self.offset = offset
    }
}

public struct SearchResult: Sendable, Identifiable, Equatable {
    public var id: String { item.id }
    public let item: FeedItem
    public let sourceTitle: String
    public let snippet: String

    public init(item: FeedItem, sourceTitle: String, snippet: String) {
        self.item = item
        self.sourceTitle = sourceTitle
        self.snippet = snippet
    }
}

public struct IngestSummary: Sendable, Equatable {
    public let sourceID: String
    public let insertedCount: Int
    public let updatedCount: Int
    public let totalProcessed: Int

    public init(sourceID: String, insertedCount: Int, updatedCount: Int, totalProcessed: Int) {
        self.sourceID = sourceID
        self.insertedCount = insertedCount
        self.updatedCount = updatedCount
        self.totalProcessed = totalProcessed
    }
}

/// An authorized social account. Holds no secrets; credentials live in a `CredentialStore`.
public struct Account: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let provider: SourceProvider
    /// Server the account lives on (Mastodon instance, or Bluesky PDS).
    public let serverURL: URL
    /// Provider-scoped stable identity (Mastodon account ID, or Bluesky DID).
    public let remoteID: String
    /// Public handle, e.g. `alice@example.social` or `alice.bsky.social`.
    public var handle: String
    public var displayName: String
    public let createdAt: Date

    public init(
        id: String,
        provider: SourceProvider,
        serverURL: URL,
        remoteID: String,
        handle: String,
        displayName: String,
        createdAt: Date
    ) {
        self.id = id
        self.provider = provider
        self.serverURL = serverURL
        self.remoteID = remoteID
        self.handle = handle
        self.displayName = displayName
        self.createdAt = createdAt
    }

    /// Stable local ID: one account per (provider, server, remote identity).
    public static func makeID(provider: SourceProvider, serverURL: URL, remoteID: String) -> String {
        "acct_" + String(ContentHasher.sha256Hex("gwydion:account:v1:\(provider.rawValue):\(serverURL.absoluteString):\(remoteID)").prefix(20))
    }
}
