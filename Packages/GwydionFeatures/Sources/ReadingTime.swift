import Foundation
import GwydionCore

/// Estimated reading time for the reader's header.
enum ReadingTime {
    /// About 230 words a minute, for article-length text only (150 words or more). `nil` for short posts, and for
    /// excerpts (`isLikelyPartial`): the estimate would describe the excerpt, not the article on the original site.
    static func minutes(for item: FeedItem) -> Int? {
        guard !item.isLikelyPartial else { return nil }
        let body = item.sanitizedBody.isEmpty ? item.summary : item.sanitizedBody
        let words = body.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        guard words >= 150 else { return nil }
        return max(1, Int((Double(words) / 230).rounded()))
    }
}

extension AppModel {
    /// `ReadingTime.minutes(for:)`, counted once per item version (the word count walks the whole body).
    func readingMinutes(for item: FeedItem) -> Int? {
        let key = item.id + "|" + item.contentHash
        if let cached = readingMinutesMemo[key] { return cached }
        let minutes = ReadingTime.minutes(for: item)
        readingMinutesMemo[key] = minutes
        return minutes
    }
}
