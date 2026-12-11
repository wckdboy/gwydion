import Foundation

public struct SanitizedHTMLResult: Sendable, Equatable {
    public let plainText: String
    public let summary: String
    public let hasRemoteMedia: Bool
    public let strippedTrackingPixels: Int
    public let isLikelyPartial: Bool

    public init(
        plainText: String,
        summary: String,
        hasRemoteMedia: Bool,
        strippedTrackingPixels: Int,
        isLikelyPartial: Bool
    ) {
        self.plainText = plainText
        self.summary = summary
        self.hasRemoteMedia = hasRemoteMedia
        self.strippedTrackingPixels = strippedTrackingPixels
        self.isLikelyPartial = isLikelyPartial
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

        // 1. Remove dangerous element blocks and their inner payloads completely.
        // One pass per shape for all dangerous tags (was two passes per tag). The backreference makes each block
        // end at its own closing tag; unclosed or self-closing tags are removed by the second pass.
        let alternation = dangerousBlockTags.joined(separator: "|")
        working = replacingRegex(
            pattern: "<(\(alternation))\\b[^>]*>[\\s\\S]*?</\\1\\s*>",
            in: working,
            with: " "
        )
        // An unclosed raw-text element swallows the rest of the document in a browser; drop it too,
        // so script or style source never surfaces as reader text.
        working = replacingRegex(
            pattern: "<(?:script|style|noscript|iframe)\\b[^>]*>[\\s\\S]*$",
            in: working,
            with: " "
        )
        working = replacingRegex(
            pattern: "</?(?:\(alternation))\\b[^>]*/?>",
            in: working,
            with: " "
        )

        // 2. Remove HTML comments.
        working = replacingRegex(pattern: "<!--[\\s\\S]*?-->", in: working, with: "")

        // 3. Detect remote media and strip 1x1 tracking pixels.
        let imgMatches = matchesRegex(pattern: "<img\\b[^>]*>", in: working)
        var trackingPixels = 0
        var nonTrackingImages = 0
        for imgTag in imgMatches {
            if isTrackingPixelTag(imgTag) {
                trackingPixels += 1
            } else if imgTag.lowercased().contains("http://") || imgTag.lowercased().contains("https://") {
                nonTrackingImages += 1
            }
        }

        // 4. Preserve structural breaks before stripping remaining HTML tags.
        working = replacingRegex(pattern: "(?i)<br\\s*/?>", in: working, with: "\n")
        working = replacingRegex(pattern: "(?i)</(p|div|li|h[1-6]|blockquote|tr|article|section)>", in: working, with: "\n\n")
        working = replacingRegex(pattern: "(?i)<li\\b[^>]*>", in: working, with: "• ")

        // 5. Strip all remaining tags.
        working = replacingRegex(pattern: "<[^>]+>", in: working, with: "")

        // 6. Decode HTML entities safely.
        let decoded = decodeHTMLEntities(working)

        // 7. Normalize whitespace while retaining paragraph breaks.
        let paragraphs = decoded
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { line in
                line.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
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
            || lower.contains("continue reading")
            || lower.contains("read more")

        return SanitizedHTMLResult(
            plainText: plainText,
            summary: summary,
            hasRemoteMedia: nonTrackingImages > 0,
            strippedTrackingPixels: trackingPixels,
            isLikelyPartial: isPartial
        )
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
        let singleLine = text
            .replacingOccurrences(of: "\n+", with: " ", options: .regularExpression)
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

    private static func replacingRegex(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = regexCache.regex(pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private static func matchesRegex(pattern: String, in text: String) -> [String] {
        guard let regex = regexCache.regex(pattern) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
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
        guard text.contains("&") else { return text }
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

private final class RegexCache: @unchecked Sendable {
    private let lock = NSLock()
    private var compiled: [String: NSRegularExpression] = [:]

    func regex(_ pattern: String) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let regex = compiled[pattern] { return regex }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        compiled[pattern] = regex
        return regex
    }
}
