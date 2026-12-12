import Foundation
import Testing
import GwydionCore
@testable import GwydionFeatures

/// The reader's "N min read" (review of PR #47): nothing for short posts or excerpts.
@Suite("Reading time")
struct ReadingTimeTests {
    private func item(words: Int, partial: Bool = false) -> FeedItem {
        let body = Array(repeating: "word", count: words).joined(separator: " ")
        return FeedItem(
            id: "i\(words)\(partial)",
            sourceID: "s",
            externalID: "e",
            publishedAt: .now,
            ingestedAt: .now,
            title: "Title",
            summary: "",
            sanitizedBody: body,
            contentHash: "h\(words)",
            isLikelyPartial: partial
        )
    }

    @Test("Article-length text gets an estimate at about 230 words a minute")
    func article() {
        #expect(ReadingTime.minutes(for: item(words: 1150)) == 5)
        #expect(ReadingTime.minutes(for: item(words: 150)) == 1)
    }

    @Test("Short posts get none")
    func short() {
        #expect(ReadingTime.minutes(for: item(words: 149)) == nil)
    }

    @Test("Excerpts get none: the estimate would describe the excerpt, not the article")
    func partial() {
        #expect(ReadingTime.minutes(for: item(words: 2000, partial: true)) == nil)
    }
}
