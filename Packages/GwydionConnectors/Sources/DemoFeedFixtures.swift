import Foundation
import GwydionCore

/// Deterministic synthetic demo feeds for first-run exploration and offline testing.
/// Clearly labeled as synthetic demo data; requires no account or network access.
public enum DemoFeedFixtures {
    public struct Bundle: Sendable {
        public let sources: [Source]
        public let itemsBySourceID: [String: [FeedItem]]
    }

    public static func makeBundle(referenceDate: Date = Date()) -> Bundle {
        let s1URL = URL(string: "https://demo.gwydion.invalid/systems/feed.xml")!
        let s2URL = URL(string: "https://demo.gwydion.invalid/design/atom.xml")!
        let s3URL = URL(string: "https://demo.gwydion.invalid/science/feed.json")!

        let source1 = Source(
            id: ContentHasher.stableSourceID(feedURL: s1URL),
            feedURL: s1URL,
            siteURL: URL(string: "https://demo.gwydion.invalid/systems"),
            title: "Systems & Compilers Dispatch (Demo)",
            groupName: "Engineering",
            provider: .demo,
            health: .healthy,
            lastFetchedAt: referenceDate,
            capabilities: .openFeedDefault
        )
        let source2 = Source(
            id: ContentHasher.stableSourceID(feedURL: s2URL),
            feedURL: s2URL,
            siteURL: URL(string: "https://demo.gwydion.invalid/design"),
            title: "Calm Interfaces Review (Demo)",
            groupName: "Design",
            provider: .demo,
            health: .healthy,
            lastFetchedAt: referenceDate,
            capabilities: .openFeedDefault
        )
        let source3 = Source(
            id: ContentHasher.stableSourceID(feedURL: s3URL),
            feedURL: s3URL,
            siteURL: URL(string: "https://demo.gwydion.invalid/science"),
            title: "Northern Research Notes (Demo)",
            groupName: "Research",
            provider: .demo,
            health: .healthy,
            lastFetchedAt: referenceDate,
            capabilities: .openFeedDefault
        )

        func makeItem(
            source: Source,
            slug: String,
            title: String,
            author: String,
            minutesAgo: Double,
            body: String,
            isPartial: Bool = false
        ) -> FeedItem {
            let published = referenceDate.addingTimeInterval(-minutesAgo * 60)
            let url = URL(string: "https://demo.gwydion.invalid/\(slug)")!
            let sanitized = HTMLSanitizer.sanitize(body)
            return FeedItem(
                id: ContentHasher.stableItemID(sourceID: source.id, externalID: slug),
                sourceID: source.id,
                externalID: slug,
                canonicalURL: url,
                author: author,
                publishedAt: published,
                publishedAtFallback: false,
                ingestedAt: referenceDate,
                title: title,
                summary: sanitized.summary,
                sanitizedBody: sanitized.plainText,
                contentHash: ContentHasher.sha256Hex("\(title)\n\(sanitized.plainText)"),
                hasRemoteMedia: false,
                isLikelyPartial: isPartial
            )
        }

        let items1: [FeedItem] = [
            makeItem(
                source: source1,
                slug: "systems/sqlite-fts5-local-first",
                title: "Designing Local-First Full-Text Search with SQLite FTS5",
                author: "Maren Lindholm",
                minutesAgo: 25,
                body: """
                <p>Modern mobile hardware can query tens of thousands of cached articles in milliseconds without sending a single search term to a remote server.</p>
                <p>By pairing WAL-mode SQLite with an FTS5 index synchronized inside the same transaction as item ingestion, deletions cascade cleanly and offline queries stay deterministic.</p>
                <p>Keep query parsing defensive: quote user tokens before constructing FTS expressions so punctuation such as C++ or hyphenated identifiers never triggers syntax errors.</p>
                """
            ),
            makeItem(
                source: source1,
                slug: "systems/swift6-actor-isolation",
                title: "Structured Concurrency Patterns for Feed Fetch Coordinators",
                author: "Kasper Nørgaard",
                minutesAgo: 140,
                body: """
                <p>Background syndication fetches should never block the main actor. Isolating fetch coordination and SQLite writes inside actors keeps scrolling steady at display refresh rates.</p>
                <p>Equally important is per-source error isolation: a rate-limited or broken feed must surface clear diagnostics without preventing healthy feeds from updating.</p>
                <p>Always commit fetch cursors only after the corresponding item batch commits to local storage.</p>
                """
            ),
        ]

        let items2: [FeedItem] = [
            makeItem(
                source: source2,
                slug: "design/finite-editions-vs-infinite-scroll",
                title: "Why Finite Editions Restore Reading Closure",
                author: "Freja Holm",
                minutesAgo: 65,
                body: """
                <p>An infinite timeline turns keeping up into an unfinishable chore. Freezing a chronological edition snapshot gives the reader a clear beginning, middle, and end.</p>
                <p>When new articles arrive during a reading session, they wait patiently behind an explicit refresh banner instead of shifting the list underneath your thumb.</p>
                <p>When every entry is read or skipped, the interface stops cleanly—no streaks, no guilt, and no automatic autoplay into another queue.</p>
                """
            ),
            makeItem(
                source: source2,
                slug: "design/editorial-contrast-audit",
                title: "Auditing Editorial Color Palettes for WCAG AA Contrast",
                author: "Soren Dalgaard",
                minutesAgo: 215,
                body: """
                <p>Warm ivory surfaces and forest-green accents feel calm and tactile, but muted secondary labels often dip just below the 4.5:1 contrast threshold when eyeballed.</p>
                <p>Automated relative-luminance unit tests verify every ink-on-canvas pair in both light and dark modes before a single build reaches testers.</p>
                """
            ),
        ]

        let items3: [FeedItem] = [
            makeItem(
                source: source3,
                slug: "science/arctic-weather-buoys",
                title: "Autonomous Drift Buoys Map Winter Sea-Ice Thickness Across Fram Strait",
                author: "Dr. Astrid Vestergaard",
                minutesAgo: 110,
                body: """
                <p>A new open-data release from polar oceanographers combines acoustic sonar profiles with satellite altimetry to track multi-year ice drift in real time.</p>
                <p>Researchers published the complete calibration tables and reproducible notebooks under permissive open-science licenses for independent verification.</p>
                """
            ),
            makeItem(
                source: source3,
                slug: "science/promotional-sponsored-digest-example",
                title: "Sponsored Announcement: Annual Hardware Showcase Passes",
                author: "Events Desk",
                minutesAgo: 310,
                body: "<p>Early registration is open for the autumn engineering showcase. Continue reading on the event site...</p>",
                isPartial: true
            ),
        ]

        return Bundle(
            sources: [source1, source2, source3],
            itemsBySourceID: [
                source1.id: items1,
                source2.id: items2,
                source3.id: items3,
            ]
        )
    }
}
