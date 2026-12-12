import Foundation
import Synchronization

public struct SanitizedHTMLResult: Sendable, Equatable {
    public let plainText: String
    public let summary: String
    public let hasRemoteMedia: Bool
    public let strippedTrackingPixels: Int
    public let isLikelyPartial: Bool
    /// `<img>` references in document order (outside removed script/style/iframe/comment blocks),
    /// minus obvious tracking pixels. URLs are unresolved and unvalidated: callers resolve them
    /// against the item URL and apply `ImageReferencePolicy` (`HTMLImageReference.displayableURL`).
    public let images: [HTMLImageReference]

    public init(
        plainText: String,
        summary: String,
        hasRemoteMedia: Bool,
        strippedTrackingPixels: Int,
        isLikelyPartial: Bool,
        images: [HTMLImageReference] = []
    ) {
        self.plainText = plainText
        self.summary = summary
        self.hasRemoteMedia = hasRemoteMedia
        self.strippedTrackingPixels = strippedTrackingPixels
        self.isLikelyPartial = isLikelyPartial
        self.images = images
    }
}

/// Sanitizes untrusted feed HTML into safe, script-free reader prose and summary text.
/// Blocks embedded scripts/iframes/styles/event handlers and detects remote media & 1x1 tracking pixels.
public enum HTMLSanitizer {
    private static let dangerousBlockTags = [
        "script", "style", "iframe", "object", "embed", "form", "noscript", "svg", "canvas",
    ]

    public static func sanitize(_ rawHTML: String) -> SanitizedHTMLResult {
        var working = rawHTML

        // 1. Remove dangerous element blocks and their inner payloads completely. Each block ends at its own
        // closing tag; unclosed or self-closing tags are removed by the next two steps.
        working = removingDangerousBlocks(working)
        // An unclosed raw-text element swallows the rest of the document in a browser; drop it too,
        // so script or style source never surfaces as reader text.
        working = removingUnclosedRawText(working)
        let alternation = dangerousBlockTags.joined(separator: "|")
        working = replacingRegex(
            pattern: "</?(?:\(alternation))\\b[^>]*/?>",
            in: working,
            with: " ",
            endingAt: ">"
        )

        // 2. Remove HTML comments.
        working = replacingRegex(pattern: "<!--[\\s\\S]*?-->", in: working, with: "", endingAt: "-->")

        // 3. Detect remote media and strip 1x1 tracking pixels.
        let imgMatches = matchesRegex(pattern: "<img\\b[^>]*>", in: working, endingAt: ">")
        var trackingPixels = 0
        var nonTrackingImages = 0
        var images: [HTMLImageReference] = []
        for imgTag in imgMatches {
            let reference = imageReference(fromTag: imgTag)
            let isTracking = isTrackingPixelTag(imgTag)
                || (reference.flatMap { URL(string: $0.source.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .map(ImageReferencePolicy.isTrackingURL) ?? false)
                || reference.map { ($0.width ?? .max) <= ImageReferencePolicy.maxPixelDimension || ($0.height ?? .max) <= ImageReferencePolicy.maxPixelDimension } ?? false
            if isTracking {
                trackingPixels += 1
                continue
            }
            let lowerTag = imgTag.lowercased()
            if containsASCII(lowerTag, "http://") || containsASCII(lowerTag, "https://") {
                nonTrackingImages += 1
            }
            if let reference, images.count < maxImageReferences, !images.contains(where: { $0.source == reference.source }) {
                images.append(reference)
            }
        }

        // 4. Preserve structural breaks before stripping remaining HTML tags.
        working = replacingRegex(pattern: "(?i)<br\\s*/?>", in: working, with: "\n")
        working = replacingRegex(pattern: "(?i)</(p|div|li|h[1-6]|blockquote|tr|article|section)>", in: working, with: "\n\n")
        working = replacingRegex(pattern: "(?i)<li\\b[^>]*>", in: working, with: "• ", endingAt: ">")

        // 5. Strip all remaining tags.
        working = replacingRegex(pattern: "<[^>]+>", in: working, with: "", endingAt: ">")

        // 6. Decode HTML entities safely.
        let decoded = decodeHTMLEntities(working)

        // 7. Normalize whitespace while retaining paragraph breaks.
        // The replacements below are skipped when they cannot change anything (no carriage return; no tab or double
        // space in a line): on typical feed text they were a third of the sanitizer's time (issue #51).
        let unixNewlines = decoded.utf8.contains(UInt8(ascii: "\r"))
            ? decoded.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            : decoded
        let paragraphs = unixNewlines
            .components(separatedBy: "\n")
            .map { line in
                let collapsed = hasRunOfSpacesOrTab(line)
                    ? line.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
                    : line
                return collapsed.trimmingCharacters(in: .whitespaces)
            }

        var collapsed: [String] = []
        var lastWasBlank = true
        for line in paragraphs {
            if line.isEmpty {
                if !lastWasBlank {
                    collapsed.append("")
                    lastWasBlank = true
                }
            } else {
                collapsed.append(line)
                lastWasBlank = false
            }
        }
        while collapsed.last == "" {
            collapsed.removeLast()
        }

        let plainText = collapsed.joined(separator: "\n")
        let summary = buildSummary(from: plainText)
        let lower = plainText.lowercased()
        let isPartial = plainText.count < 280
            || lower.hasSuffix("...")
            || lower.hasSuffix("…")
            || containsASCII(lower, "continue reading")
            || containsASCII(lower, "read more")

        return SanitizedHTMLResult(
            plainText: plainText,
            summary: summary,
            hasRemoteMedia: nonTrackingImages > 0,
            strippedTrackingPixels: trackingPixels,
            isLikelyPartial: isPartial,
            images: images
        )
    }

    /// `text.contains(needle)` for an ASCII `needle` without line breaks. ASCII-only text is searched byte by byte:
    /// there no Unicode equivalence or grapheme rule can make the answer differ from Foundation's search. Any other
    /// text uses Foundation's `contains`, as before.
    static func containsASCII(_ text: String, _ needle: String) -> Bool {
        let haystack = text.utf8
        guard haystack.allSatisfy({ $0 < 0x80 }) else { return text.contains(needle) }
        let pattern = Array(needle.utf8)
        guard let first = pattern.first else { return true }
        guard haystack.count >= pattern.count else { return false }
        return haystack.withContiguousStorageIfAvailable { buffer -> Bool in
            let last = buffer.count - pattern.count
            var index = 0
            while index <= last {
                if buffer[index] == first {
                    var offset = 1
                    while offset < pattern.count, buffer[index + offset] == pattern[offset] { offset += 1 }
                    if offset == pattern.count { return true }
                }
                index += 1
            }
            return false
        } ?? text.contains(needle)
    }

    /// Whether `[ \t]+` → " " would change `line`: it has a tab or two spaces in a row.
    static func hasRunOfSpacesOrTab(_ line: String) -> Bool {
        var previousWasSpace = false
        for byte in line.utf8 {
            if byte == 0x09 { return true }
            if byte == 0x20 {
                if previousWasSpace { return true }
                previousWasSpace = true
            } else {
                previousWasSpace = false
            }
        }
        return false
    }

    /// Upper bound on image references kept per document (bounds storage for image-heavy posts).
    public static let maxImageReferences = 24

    /// The `src` of an `<img>` tag (falling back to `data-src`, then the first `srcset` candidate
    /// when `src` is missing or a `data:` placeholder), with its `alt`, `width` and `height`.
    static func imageReference(fromTag tag: String) -> HTMLImageReference? {
        let attributes = tagAttributes(tag)
        func usable(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  !value.lowercased().hasPrefix("data:")
            else { return nil }
            return value
        }
        let firstSrcset = attributes["srcset"].flatMap { srcset -> String? in
            let candidate = srcset.split(separator: ",").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: " ").first
            return candidate.map(String.init)
        }
        guard let source = usable(attributes["src"]) ?? usable(attributes["data-src"]) ?? usable(firstSrcset) else {
            return nil
        }
        let alt = attributes["alt"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return HTMLImageReference(
            source: source,
            altText: (alt?.isEmpty ?? true) ? nil : alt,
            width: attributes["width"].flatMap(pixelDimension),
            height: attributes["height"].flatMap(pixelDimension)
        )
    }

    /// Leading integer of a `width`/`height` attribute (`"640"`, `"640px"`); `nil` for percentages.
    public static func pixelDimension(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasSuffix("%") else { return nil }
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Int(digits.prefix(6))
    }

    /// Attribute names (lower-cased) to entity-decoded values of one tag. The first occurrence wins, as in HTML.
    ///
    /// A name starts only where no other name character precedes it and is matched possessively, so a long run
    /// of name characters without `=` is scanned once rather than once per start position (quadratic time).
    public static func tagAttributes(_ tag: String) -> [String: String] {
        guard let regex = regexCache.regex(#"(?<![-a-zA-Z0-9_:.])([a-zA-Z_:][-a-zA-Z0-9_:.]*+)\s*+=\s*+(?:"([^"]*+)"|'([^']*+)'|([^\s"'>]++))"#) else {
            return [:]
        }
        var result: [String: String] = [:]
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        for match in regex.matches(in: tag, options: [], range: range) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let name = tag[nameRange].lowercased()
            guard result[name] == nil else { continue }
            for group in 2...4 {
                if let valueRange = Range(match.range(at: group), in: tag) {
                    result[name] = decodeHTMLEntities(String(tag[valueRange]))
                    break
                }
            }
        }
        return result
    }

    private static func isTrackingPixelTag(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        let hasTinyWidth = lower.range(of: "width\\s*=\\s*[\"']?1[\"']?\\b", options: .regularExpression) != nil
        let hasTinyHeight = lower.range(of: "height\\s*=\\s*[\"']?1[\"']?\\b", options: .regularExpression) != nil
        if hasTinyWidth && hasTinyHeight {
            return true
        }
        if lower.contains("pixel") || lower.contains("/open?") || lower.contains("track.") {
            return hasTinyWidth || hasTinyHeight || lower.contains("display:none")
        }
        return false
    }

    private static func buildSummary(from text: String, maxLength: Int = 220) -> String {
        let singleLine = replacingRegex(pattern: "\n+", in: text, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > maxLength else { return singleLine }
        let idx = singleLine.index(singleLine.startIndex, offsetBy: maxLength)
        let prefix = String(singleLine[..<idx])
        if let lastSpace = prefix.lastIndex(of: " ") {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }

    /// Compiled once per pattern (the pattern set is small and fixed); `NSRegularExpression` is
    /// immutable and safe to share across threads for matching.
    private static let regexCache = RegexCache()

    // MARK: Linear-time matching
    //
    // Feed HTML is untrusted. A pattern such as `<img\b[^>]*>` rescans to the end of the text from every start
    // that has no `>` after it, so a body of 20 000 `<img ` took over half a minute (issue #52). Every pattern
    // here ends in a fixed terminator, and no match can end after the terminator's last occurrence; searching
    // only up to there gives the same matches in linear time.

    private static func replacingRegex(pattern: String, in text: String, with replacement: String, endingAt terminator: String? = nil) -> String {
        guard let regex = regexCache.regex(pattern), let range = searchRange(in: text, endingAt: terminator) else {
            return text
        }
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private static func matchesRegex(pattern: String, in text: String, endingAt terminator: String) -> [String] {
        guard let regex = regexCache.regex(pattern), let range = searchRange(in: text, endingAt: terminator) else {
            return []
        }
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    /// The text up to the end of the last `terminator` (all of it when `terminator` is nil), or nil when the
    /// terminator never occurs and so nothing can match.
    private static func searchRange(in text: String, endingAt terminator: String?) -> NSRange? {
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let terminator else { return whole }
        let last = (text as NSString).range(of: terminator, options: .backwards)
        guard last.location != NSNotFound else { return nil }
        return NSRange(location: 0, length: NSMaxRange(last))
    }

    /// Replaces each dangerous element and its content with a space: from `<name …>` to the first `</name>`
    /// after it (`<(names)\b[^>]*>[\s\S]*?</\1\s*>`). A name whose opening tag finds no closing tag is
    /// dropped from the search, as no later opening tag of that name can find one either; without that, every
    /// unclosed `<script>` would rescan the rest of the text.
    static func removingDangerousBlocks(_ text: String) -> String {
        guard let bound = searchRange(in: text, endingAt: ">") else { return text }
        let source = text as NSString
        var names = dangerousBlockTags
        var output = ""
        var copied = 0
        var searchFrom = 0
        while !names.isEmpty, searchFrom < NSMaxRange(bound) {
            // One capture group per name, so the match says which name it found however it was spelled.
            let groups = names.map { "(\($0))" }.joined(separator: "|")
            guard let opening = regex("<(?:\(groups))\\b[^>]*>", cached: names.count == dangerousBlockTags.count),
                  let open = opening.firstMatch(in: text, range: NSRange(location: searchFrom, length: NSMaxRange(bound) - searchFrom)),
                  let index = (1...names.count).first(where: { open.range(at: $0).location != NSNotFound })
            else { break }
            let name = names[index - 1]
            let afterOpen = NSMaxRange(open.range)
            if let closing = regexCache.regex("</\(name)\\s*>"),
               let close = closing.firstMatch(in: text, range: NSRange(location: afterOpen, length: source.length - afterOpen)) {
                output += source.substring(with: NSRange(location: copied, length: open.range.location - copied)) + " "
                copied = NSMaxRange(close.range)
                searchFrom = copied
            } else {
                names.remove(at: index - 1)
                searchFrom = open.range.location + 1
            }
        }
        return output + source.substring(from: copied)
    }

    /// Replaces everything from the first opening `script`, `style`, `noscript` or `iframe` tag to the end of
    /// the text with a space (`<(?:script|style|noscript|iframe)\b[^>]*>[\s\S]*$`).
    static func removingUnclosedRawText(_ text: String) -> String {
        guard let bound = searchRange(in: text, endingAt: ">"),
              let opening = regexCache.regex("<(?:script|style|noscript|iframe)\\b[^>]*>"),
              let open = opening.firstMatch(in: text, range: bound)
        else { return text }
        return (text as NSString).substring(to: open.range.location) + " "
    }

    /// A compiled pattern, kept in the shared cache when `cached` (the fixed patterns) and built afresh
    /// otherwise, so input-dependent patterns cannot grow the cache.
    private static func regex(_ pattern: String, cached: Bool) -> NSRegularExpression? {
        cached ? regexCache.regex(pattern) : try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let namedEntities: [String: String] = [
        "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "copy": "©", "reg": "®",
        "trade": "™", "middot": "·", "bull": "•", "aelig": "æ", "oslash": "ø", "aring": "å",
        "AElig": "Æ", "Oslash": "Ø", "Aring": "Å", "eacute": "é", "uuml": "ü", "ouml": "ö", "auml": "ä",
    ]

    /// Decodes named and numeric character references in a single left-to-right pass, so a decoded
    /// `&` never starts another reference (`&amp;lt;` → `&lt;`, not `<`). Unknown references and
    /// invalid code points are left as written.
    public static func decodeHTMLEntities(_ text: String) -> String {
        // A byte check: text without an ampersand byte has nothing to decode. (Any text Foundation's `contains("&")`
        // matched has one; the few extra cases it finds, such as "&" plus a combining mark, decode to themselves.)
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        var output = ""
        output.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&",
                  let semicolon = text[index...].prefix(34).firstIndex(of: ";")
            else {
                output.append(character)
                index = text.index(after: index)
                continue
            }
            let name = text[text.index(after: index)..<semicolon]
            if let decoded = decodeReference(name) {
                output.append(decoded)
                index = text.index(after: semicolon)
            } else {
                output.append(character)
                index = text.index(after: index)
            }
        }
        return output
    }

    private static func decodeReference(_ name: Substring) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value: UInt32?
            if digits.first == "x" || digits.first == "X" {
                value = UInt32(digits.dropFirst(), radix: 16)
            } else {
                value = UInt32(digits, radix: 10)
            }
            guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
            return String(Character(scalar))
        }
        return namedEntities[String(name)]
    }
}

private final class RegexCache: Sendable {
    private let compiled = Mutex<[String: NSRegularExpression]>([:])

    func regex(_ pattern: String) -> NSRegularExpression? {
        compiled.withLock { compiled in
            if let regex = compiled[pattern] { return regex }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            compiled[pattern] = regex
            return regex
        }
    }
}
