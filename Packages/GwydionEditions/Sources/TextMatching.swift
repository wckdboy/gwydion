import Foundation

/// Locale-independent text folding and matching used by the smart filter rules (issue #17).
/// Everything here is pure and deterministic: the same input always yields the same bytes, on any
/// device and in any app language (`locale: nil`), so an edition never depends on the reader's locale.
enum TextFolding {
    /// Case- and width-insensitive UTF-8 bytes of `text`, optionally also diacritic-insensitive
    /// (`é`→`e`, `å`→`a`; letters such as `æ` and `ø` have no decomposition and stay as they are).
    /// `cache` memoizes per-scalar folds across calls (one cache per evaluation; not thread-safe).
    static func fold(_ text: String, ignoringDiacritics: Bool, cache: FoldCache? = nil) -> [UInt8] {
        foldReporting(text, ignoringDiacritics: ignoringDiacritics, cache: cache ?? FoldCache()).bytes
    }

    /// `fold`, plus whether the text folds to the same bytes with and without diacritic folding
    /// (true for ASCII and for text whose only non-ASCII letters have no diacritics, such as `æ`/`ø`).
    static func foldReporting(_ text: String, ignoringDiacritics: Bool, cache: FoldCache) -> (bytes: [UInt8], modeIndependent: Bool) {
        var text = text
        let result: (bytes: [UInt8], modeIndependent: Bool)? = text.withUTF8 { utf8 in
            var modeIndependent = true
            var failed = false
            // A scalar folds to at most a few scalars (`ß` → `ss`, `ﬃ` → `ffi`); grow if ever exceeded.
            var capacity = utf8.count + 16
            var bytes: [UInt8] = []
            while true {
                var overflow = false
                bytes = [UInt8](unsafeUninitializedCapacity: capacity) { buffer, initialized in
                    var count = 0
                    var index = 0
                    while index < utf8.count {
                        let byte = utf8[index]
                        if byte < 0x80 {
                            guard count < capacity else { overflow = true; break }
                            buffer[count] = byte &- 0x41 < 26 ? byte | 0x20 : byte
                            count += 1
                            index += 1
                            continue
                        }
                        let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
                        guard index + length <= utf8.count else { failed = true; break }
                        var value = UInt32(byte) & (length == 2 ? 0x1F : length == 3 ? 0x0F : 0x07)
                        for offset in 1..<length { value = value << 6 | UInt32(utf8[index + offset] & 0x3F) }
                        index += length
                        guard let scalar = Unicode.Scalar(value),
                              let folded = cache.fold(scalar, ignoringDiacritics: ignoringDiacritics)
                        else { failed = true; break }
                        if !folded.modeIndependent { modeIndependent = false }
                        guard count + folded.bytes.count <= capacity else { overflow = true; break }
                        for foldedByte in folded.bytes {
                            buffer[count] = foldedByte
                            count += 1
                        }
                    }
                    initialized = count
                }
                if failed { return nil }
                if !overflow { break }
                capacity *= 3
            }
            return (bytes, modeIndependent)
        }
        if let result { return result }
        // Combining sequences and conjoining jamo need whole-string canonical composition first, so
        // decomposed input (`a` + U+030A) folds exactly like `å`.
        let composed = text.precomposedStringWithCanonicalMapping
        let bytes = Array(composed.folding(options: options(ignoringDiacritics), locale: nil).utf8)
        let other = Array(composed.folding(options: options(!ignoringDiacritics), locale: nil).utf8)
        return (bytes, bytes == other)
    }

    static func options(_ ignoringDiacritics: Bool) -> String.CompareOptions {
        ignoringDiacritics ? [.caseInsensitive, .widthInsensitive, .diacriticInsensitive] : [.caseInsensitive, .widthInsensitive]
    }

    static func isBoundary(_ bytes: UnsafeBufferPointer<UInt8>, before index: Int) -> Bool {
        guard index > 0 else { return true }
        var start = index - 1
        while start > 0, bytes[start] & 0xC0 == 0x80 { start -= 1 }
        return !isWordScalar(decode(bytes, at: start))
    }

    static func isBoundary(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        guard index < bytes.count else { return true }
        return !isWordScalar(decode(bytes, at: index))
    }

    private static func decode(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Unicode.Scalar? {
        let lead = bytes[index]
        if lead < 0x80 { return Unicode.Scalar(lead) }
        var iterator = bytes[index...].makeIterator()
        var decoder = UTF8()
        if case let .scalarValue(scalar) = decoder.decode(&iterator) { return scalar }
        return nil
    }

    static func isWordScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return false }
        if scalar.isASCII {
            let value = scalar.value
            return (0x30...0x39).contains(value) || (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
        }
        let properties = scalar.properties
        if properties.isAlphabetic || properties.numericType != nil { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// At most `limit` characters of `text` are counted, so long bodies cost no more than short ones.
    static func characterCount(_ text: Substring, atMost limit: Int) -> Int {
        var count = 0
        for _ in text {
            count += 1
            if count >= limit { break }
        }
        return count
    }
}

/// Memoized per-scalar folds. A scalar that needs composition with its neighbours (a combining
/// mark or a conjoining jamo) has no per-scalar fold, which sends the string to the slow path.
final class FoldCache {
    struct Folded {
        let bytes: [UInt8]
        /// The scalar folds the same with and without diacritic folding.
        let modeIndependent: Bool
    }

    private enum Entry { case folds(insensitive: Folded, sensitive: Folded), contextual }
    private var entries: [UInt32: Entry] = [:]

    func fold(_ scalar: Unicode.Scalar, ignoringDiacritics: Bool) -> Folded? {
        let entry: Entry
        if let cached = entries[scalar.value] {
            entry = cached
        } else {
            let value = scalar.value
            if scalar.properties.canonicalCombiningClass != .notReordered
                || (0x1100...0x11FF).contains(value) || (0xA960...0xA97F).contains(value) || (0xD7B0...0xD7FF).contains(value) {
                entry = .contextual
            } else {
                let single = String(scalar).precomposedStringWithCanonicalMapping
                let insensitive = Array(single.folding(options: TextFolding.options(true), locale: nil).utf8)
                let sensitive = Array(single.folding(options: TextFolding.options(false), locale: nil).utf8)
                let same = insensitive == sensitive
                entry = .folds(
                    insensitive: Folded(bytes: insensitive, modeIndependent: same),
                    sensitive: Folded(bytes: sensitive, modeIndependent: same)
                )
            }
            entries[value] = entry
        }
        guard case let .folds(insensitive, sensitive) = entry else { return nil }
        return ignoringDiacritics ? insensitive : sensitive
    }
}

/// Aho-Corasick automaton over folded UTF-8 bytes: finds every keyword in one pass over a text,
/// however many keywords there are (issue #17 performance budget).
struct KeywordAutomaton {
    /// Bytes that occur in no keyword share class 0, so the transition table stays small enough
    /// to live in cache: `transitions[state * classCount + byteClass[byte]]`.
    private let byteClass: [UInt8]
    private let classCount: Int
    private let transitions: [Int32]
    /// Keywords ending in state `s` are `outputIDs[outputStart[s]..<outputStart[s + 1]]`.
    private let outputStart: [Int32]
    private let outputIDs: [Int32]
    private let lengths: [Int]
    private let wholeWord: [Bool]
    let count: Int

    /// `needles[i]` must be non-empty folded keywords; `wholeWord[i]` selects word-boundary matching.
    init(needles: [[UInt8]], wholeWord: [Bool]) {
        precondition(needles.count == wholeWord.count)
        var classes = [UInt8](repeating: 0, count: 256)
        var classCount = 1
        for needle in needles {
            for byte in needle where classes[Int(byte)] == 0 {
                classes[Int(byte)] = UInt8(classCount)
                classCount += 1
            }
        }
        var children: [[Int: Int32]] = [[:]]
        var terminal: [[Int32]] = [[]]
        for (index, needle) in needles.enumerated() {
            var state: Int32 = 0
            for byte in needle {
                let symbol = Int(classes[Int(byte)])
                if let next = children[Int(state)][symbol] {
                    state = next
                } else {
                    let next = Int32(children.count)
                    children[Int(state)][symbol] = next
                    children.append([:])
                    terminal.append([])
                    state = next
                }
            }
            terminal[Int(state)].append(Int32(index))
        }
        let stateCount = children.count
        var table = [Int32](repeating: 0, count: stateCount * classCount)
        var fail = [Int32](repeating: 0, count: stateCount)
        var outputs = terminal
        var queue: [Int32] = []
        for symbol in 0..<classCount {
            if let child = children[0][symbol] {
                table[symbol] = child
                queue.append(child)
            }
        }
        var head = 0
        while head < queue.count {
            let state = Int(queue[head])
            head += 1
            outputs[state] += outputs[Int(fail[state])]
            for symbol in 0..<classCount {
                if let child = children[state][symbol] {
                    fail[Int(child)] = table[Int(fail[state]) * classCount + symbol]
                    table[state * classCount + symbol] = child
                    queue.append(child)
                } else {
                    table[state * classCount + symbol] = table[Int(fail[state]) * classCount + symbol]
                }
            }
        }
        var starts: [Int32] = [0]
        var ids: [Int32] = []
        for output in outputs {
            ids += output.sorted()
            starts.append(Int32(ids.count))
        }
        byteClass = classes
        self.classCount = classCount
        transitions = table
        outputStart = starts
        outputIDs = ids
        lengths = needles.map(\.count)
        self.wholeWord = wholeWord
        count = needles.count
    }

    /// Sets bit `i` of `matched` for every keyword `i` found in `text`.
    func scan(_ text: [UInt8], into matched: inout [UInt64]) {
        let classCount = classCount
        text.withUnsafeBufferPointer { bytes in
            transitions.withUnsafeBufferPointer { table in
                byteClass.withUnsafeBufferPointer { classes in
                    outputStart.withUnsafeBufferPointer { starts in
                        var state = 0
                        for index in 0..<bytes.count {
                            state = Int(table[state &* classCount &+ Int(classes[Int(bytes[index])])])
                            let first = Int(starts[state]), end = Int(starts[state &+ 1])
                            if first == end { continue }
                            for slot in first..<end {
                                let id = Int(outputIDs[slot])
                                if wholeWord[id] {
                                    let start = index + 1 - lengths[id]
                                    guard TextFolding.isBoundary(bytes, before: start), TextFolding.isBoundary(bytes, at: index + 1) else { continue }
                                }
                                matched[id >> 6] |= 1 << UInt64(id & 63)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Whether `needle` occurs in `haystack` (both folded the same way). Convenience for one-off checks.
    static func contains(_ haystack: [UInt8], _ needle: [UInt8], wholeWord: Bool) -> Bool {
        guard !needle.isEmpty else { return false }
        var bits: [UInt64] = [0]
        KeywordAutomaton(needles: [needle], wholeWord: [wholeWord]).scan(haystack, into: &bits)
        return bits[0] != 0
    }
}

/// Keys that identify the same story published twice (issue #17 duplicate rule).
enum DuplicateKeys {
    /// Tracking parameters removed before comparing links. Names are compared lowercased; any
    /// parameter starting with `utm_` is also removed.
    static let trackingParameters: Set<String> = ["fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid"]

    /// A scheme-, `www.`-, fragment-, trailing-slash- and tracking-parameter-insensitive key for an
    /// http(s) link, or `nil` for any other kind of URL.
    static func urlKey(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if host.hasSuffix(".") { host.removeLast() }
        var key = host
        if let port = components.port, !(scheme == "http" && port == 80), !(scheme == "https" && port == 443) {
            key += ":\(port)"
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        key += path
        let kept = (components.percentEncodedQueryItems ?? []).filter { item in
            let name = item.name.lowercased()
            return !name.hasPrefix("utm_") && !trackingParameters.contains(name)
        }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        if let query = components.percentEncodedQuery, !query.isEmpty { key += "?" + query }
        return key
    }

    /// Minimum normalized title size for title-based matching, so short generic titles
    /// ("Untitled", "Open thread") never mark unrelated items as duplicates.
    static let minimumTitleWords = 3
    static let minimumTitleLength = 16

    /// Case-, diacritic- and punctuation-insensitive form of a title, or `nil` when it is too short
    /// to identify a story.
    static func titleKey(_ title: String, cache: FoldCache = FoldCache()) -> String? {
        guard !title.isEmpty else { return nil }
        let folded = TextFolding.fold(title, ignoringDiacritics: true, cache: cache)
        var key: [UInt8] = []
        key.reserveCapacity(folded.count)
        var words = 0
        var inWord = false
        var index = 0
        while index < folded.count {
            let byte = folded[index]
            let length = byte < 0x80 ? 1 : byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : 2
            let end = min(index + length, folded.count)
            let isWord: Bool
            if byte < 0x80 {
                isWord = (byte &- 0x30 < 10) || (byte &- 0x61 < 26)
            } else {
                isWord = TextFolding.isWordScalar(String(decoding: folded[index..<end], as: UTF8.self).unicodeScalars.first)
            }
            if isWord {
                if !inWord {
                    if words > 0 { key.append(0x20) }
                    words += 1
                    inWord = true
                }
                key.append(contentsOf: folded[index..<end])
            } else {
                inWord = false
            }
            index = end
        }
        let string = String(decoding: key, as: UTF8.self)
        guard words >= minimumTitleWords, string.count >= minimumTitleLength else { return nil }
        return string
    }
}

/// Heuristics for posts that carry nothing but links (issue #17 link-only rule).
enum LinkText {
    private static let trimmed = CharacterSet(charactersIn: "()[]{}<>\"'“”‘’«»,;:!?….")
        .union(.whitespacesAndNewlines)

    enum Content { case empty, links, words }

    /// `.words` as soon as one token is a word that is not a link, `.links` when every word-bearing
    /// token is a link, `.empty` when there are no words or links at all.
    static func classify(_ text: Substring) -> Content {
        var sawLink = false
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            while index < scalars.endIndex, isSeparator(scalars[index]) { index = scalars.index(after: index) }
            guard index < scalars.endIndex else { break }
            let start = index
            while index < scalars.endIndex, !isSeparator(scalars[index]) { index = scalars.index(after: index) }
            let token = scalars[start..<index]
            // Cheap rejection first: a link needs a dot.
            guard token.contains(".") else {
                if token.contains(where: TextFolding.isWordScalar) { return .words }
                continue
            }
            let candidate = String(token).trimmingCharacters(in: trimmed)
            if candidate.isEmpty { continue }
            if looksLikeLink(candidate) {
                sawLink = true
            } else if candidate.unicodeScalars.contains(where: TextFolding.isWordScalar) {
                return .words
            }
        }
        return sawLink ? .links : .empty
    }

    /// `true` when `text` contains at least one link and no other word.
    static func isLinkOnly(_ text: Substring) -> Bool { classify(text) == .links }

    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII ? scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" : scalar.properties.isWhitespace
    }

    /// `https://…`, `http://…`, `www.…`, or a bare `host.tld/path` (Bluesky shows links without a
    /// scheme). A bare `name.ext` without a path is not a link, so "file.txt" stays a word.
    static func looksLikeLink(_ token: String) -> Bool {
        var rest = Substring(token.lowercased())
        var explicit = false
        for prefix in ["https://", "http://"] where rest.hasPrefix(prefix) {
            rest = rest.dropFirst(prefix.count)
            explicit = true
            break
        }
        if rest.hasPrefix("www.") { explicit = true }
        let host = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard isHost(host) else { return false }
        return explicit || host.endIndex < rest.endIndex
    }

    private static func isHost(_ host: Substring) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
