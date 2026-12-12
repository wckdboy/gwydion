import Foundation
import GwydionCore

/// The reader's paragraphs, exactly as `ReaderPage` shows them: the sanitized body (or the summary when there is no
/// body) split at blank lines, empty paragraphs dropped. Listen reads the same list, so a spoken paragraph can be
/// highlighted on screen.
enum ReaderText {
    static func paragraphs(of item: FeedItem) -> [String] {
        let body = item.sanitizedBody.isEmpty ? item.summary : item.sanitizedBody
        return body.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// One spoken unit: the title, or one paragraph of the article.
struct ListenSegment: Equatable, Sendable {
    /// What the synthesizer says (whitespace collapsed).
    let text: String
    /// The reader paragraph this segment reads, for highlighting; `nil` for the title.
    let paragraphIndex: Int?
}

/// What Listen reads for one article: its title, then its paragraphs in order. Built from cached, sanitized text
/// only; nothing is fetched. The script ends with the article: no next item is queued (GWYDION.md §4).
struct ListenScript: Equatable, Sendable {
    let itemID: String
    /// For the now-playing strip and the Lock Screen.
    let displayTitle: String
    let sourceTitle: String
    let segments: [ListenSegment]
    /// The article's language as a BCP 47 code the synthesizer understands, or `nil` for the system voice.
    let languageCode: String?

    /// `nil` when the article has no readable text.
    init?(item: FeedItem, sourceTitle: String) {
        var segments: [ListenSegment] = []
        let title = Self.speakable(item.title)
        if !title.isEmpty { segments.append(ListenSegment(text: title, paragraphIndex: nil)) }
        for (index, paragraph) in ReaderText.paragraphs(of: item).enumerated() {
            let text = Self.speakable(paragraph)
            // A separator line ("—", "* * *") has nothing to say; it keeps its index so highlighting stays aligned.
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            // A very long paragraph is read in sentence-sized parts, so no single utterance is huge.
            for part in ListenText.parts(of: text) {
                segments.append(ListenSegment(text: part, paragraphIndex: index))
            }
        }
        // A title alone is not an article to listen to.
        guard segments.contains(where: { $0.paragraphIndex != nil }) else { return nil }
        self.itemID = item.id
        self.segments = segments
        self.sourceTitle = sourceTitle
        // Social posts have no title: show the start of the post instead.
        self.displayTitle = title.isEmpty ? String(segments[0].text.prefix(80)) : title
        self.languageCode = ListenVoice.languageCode(item.language)
    }

    /// Whitespace runs (including single line breaks inside a paragraph) become one space.
    static func speakable(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Listen's text measures. Offsets are UTF-16 units, the synthesizer's own measure, so a word callback never has
/// to walk the string.
enum ListenText {
    /// Paragraphs longer than this (in UTF-16 units) are split into parts.
    static let longParagraphLength = 4000
    /// The most a part holds: whole sentences up to this length (a longer sentence is split between words).
    static let partLength = 1000

    /// `text` as one segment, or, past `longParagraphLength`, as consecutive sentence-sized parts that together
    /// say the same words.
    static func parts(of text: String) -> [String] {
        guard text.utf16.count > longParagraphLength else { return [text] }
        var parts: [String] = []
        var current = ""
        var currentLength = 0
        func flush() {
            let part = current.trimmingCharacters(in: .whitespaces)
            if !part.isEmpty { parts.append(part) }
            current = ""
            currentLength = 0
        }
        func add(_ piece: some StringProtocol) {
            let length = piece.utf16.count
            if currentLength > 0, currentLength + length > partLength { flush() }
            current += piece
            currentLength += length
        }
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.bySentences, .substringNotRequired]) { _, _, sentence, _ in
            let sentence = text[sentence]
            guard sentence.utf16.count > partLength else {
                add(sentence)
                return
            }
            // One sentence longer than a part: its words, a part at a time (the text's whitespace is single spaces).
            for word in sentence.split(separator: " ", omittingEmptySubsequences: true) {
                add(word + " ")
            }
        }
        flush()
        return parts.isEmpty ? [text] : parts
    }

    /// What is left to say of `text` from `offset` UTF-16 units on, and where that starts (moved back to the start
    /// of the character the offset falls in, so an emoji or accented letter is never cut).
    static func remainder(of text: String, fromUTF16Offset offset: Int) -> (text: String, startOffset: Int) {
        let utf16 = text.utf16
        guard offset > 0 else { return (text, 0) }
        guard let rough = utf16.index(utf16.startIndex, offsetBy: offset, limitedBy: utf16.endIndex) else { return ("", utf16.count) }
        var index = rough
        var start = offset
        while index > utf16.startIndex, index.samePosition(in: text) == nil {
            index = utf16.index(before: index)
            start -= 1
        }
        return (String(text[index...]), start)
    }
}

/// Which voice reads an article.
enum ListenVoice {
    /// Normalizes a feed's language tag ("en", "en_US", "EN-gb", "da-DK") to the BCP 47 form AVSpeech expects
    /// ("en", "en-US", "en-GB", "da-DK"). Anything that does not look like a language tag gives `nil`, which means
    /// the system's default voice.
    static func languageCode(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let parts = raw.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let language = parts.first, (2...3).contains(language.count), language.allSatisfy(\.isASCIILetter) else { return nil }
        var code = language.lowercased()
        if parts.count > 1 {
            let region = parts[1]
            if region.count == 2, region.allSatisfy(\.isASCIILetter) {
                code += "-" + region.uppercased()
            } else if region.count == 3, region.allSatisfy(\.isNumber) {
                code += "-" + region
            }
        }
        return code
    }
}

private extension Character {
    var isASCIILetter: Bool { isASCII && isLetter }
}

/// Listening speed, shown as a multiplier (0.8×–2×).
enum ListenSpeed {
    static let steps: [Double] = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0]
    static let range: ClosedRange<Double> = 0.8...2.0

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// `AVSpeechUtterance.rate` for a multiplier. The synthesizer's scale is not linear (0.5 is normal speech and
    /// 1.0 is far faster than double), so 1×–2× maps onto 0.5–0.75 and below 1× scales down from 0.5. Kept free of
    /// AVFoundation so it can be tested; 0.5 and 0.0–1.0 are AVSpeechUtterance's documented default and bounds.
    static func utteranceRate(for multiplier: Double) -> Float {
        let speed = clamped(multiplier)
        let normal = 0.5
        let rate = speed >= 1 ? normal + (speed - 1) * 0.25 : normal * speed
        return Float(min(max(rate, 0), 1))
    }

    /// "1.25×" in the current locale ("1,25×" in Danish).
    static func label(_ multiplier: Double) -> String {
        clamped(multiplier).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// Listen's position and play state for one script, without any audio: the controller turns each returned command
/// into synthesizer calls. Pure, so the queue rules are unit-tested.
struct SpeechQueue: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case idle, playing, paused, finished
    }

    /// What the synthesizer should do next.
    enum Command: Equatable, Sendable {
        /// Speak segment `index` from its start (stopping whatever is being said).
        case speak(Int)
        case pause
        case resume
        /// Stop speaking; `finished` when the article ended by itself.
        case stop(finished: Bool)
    }

    let count: Int
    private(set) var index = 0
    private(set) var status: Status = .idle

    init(count: Int) {
        self.count = max(0, count)
    }

    var isActive: Bool { status == .playing || status == .paused }

    /// Play from idle or after the end starts at the top; from pause it resumes mid-sentence.
    mutating func play() -> Command? {
        guard count > 0 else { return nil }
        switch status {
        case .playing:
            return nil
        case .paused:
            status = .playing
            return .resume
        case .idle, .finished:
            index = status == .finished ? 0 : index
            status = .playing
            return .speak(index)
        }
    }

    mutating func pause() -> Command? {
        guard status == .playing else { return nil }
        status = .paused
        return .pause
    }

    mutating func togglePlayPause() -> Command? {
        status == .playing ? pause() : play()
    }

    /// Next or previous paragraph. Skipping plays from the start of the new segment; back at the first segment
    /// restarts it, forward at the last one does nothing (the article ends where it ends).
    mutating func skip(by delta: Int) -> Command? {
        guard count > 0, delta != 0 else { return nil }
        let target = index + delta
        if delta > 0, target >= count { return nil }
        index = min(max(target, 0), count - 1)
        status = .playing
        return .speak(index)
    }

    /// The synthesizer finished the current segment: the next one, or the end of the article. Never another item.
    mutating func segmentFinished() -> Command? {
        guard status == .playing else { return nil }
        if index + 1 < count {
            index += 1
            return .speak(index)
        }
        status = .finished
        return .stop(finished: true)
    }

    mutating func stop() -> Command? {
        guard status != .idle else { return nil }
        status = .idle
        index = 0
        return .stop(finished: false)
    }
}

extension AppModel {
    /// Most scripts kept; the memo starts over past this (each one holds an article's text).
    static let listenScriptMemoLimit = 64

    /// `ListenScript(item:sourceTitle:)`, built once per item version and source title (the reader asks on every
    /// render, and building one walks the whole article).
    func listenScript(for item: FeedItem, sourceTitle: String) -> ListenScript? {
        let key = item.id + "|" + item.contentHash + "|" + sourceTitle
        if let cached = listenScriptMemo[key] { return cached }
        let script = ListenScript(item: item, sourceTitle: sourceTitle)
        if listenScriptMemo.count >= Self.listenScriptMemoLimit { listenScriptMemo.removeAll(keepingCapacity: true) }
        listenScriptMemo[key] = script
        return script
    }
}
