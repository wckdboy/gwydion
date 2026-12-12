import Foundation
import Testing
@testable import GwydionCore

/// The sanitizer's shortcuts from the performance pass (issue #51) must not change its output.
@Suite("HTML sanitizer fast paths")
struct SanitizerFastPathTests {
    @Test("containsASCII answers exactly as Foundation's contains, ASCII or not")
    func containsMatchesFoundation() {
        let pieces = ["read", " ", "more", "re", "ad more", "continue", " reading", "é", "e\u{301}", "\u{301}", "Ø", "🙂",
                      "\t", "\r\n", "\n", "http://", "https:/", "x", "READ MORE", "ﬁ", "read more\u{301}"]
        var state: UInt64 = 9
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % bound
        }
        for _ in 0..<5_000 {
            let text = (0..<next(8)).map { _ in pieces[next(pieces.count)] }.joined()
            for needle in ["read more", "continue reading", "http://", "https://"] {
                #expect(HTMLSanitizer.containsASCII(text, needle) == text.contains(needle), "\(text.debugDescription) / \(needle)")
            }
        }
    }

    @Test("A tab or two spaces in a row are exactly the lines the whitespace regex changes")
    func runDetection() {
        for line in ["", " ", "a b", "a  b", "a\tb", " a ", "a\u{301} b", "é  x", "\u{00A0}\u{00A0}", "a \u{301} b", "  "] {
            let changed = line.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression) != line
            #expect(HTMLSanitizer.hasRunOfSpacesOrTab(line) == changed, "\(line.debugDescription)")
        }
    }

    @Test("Line endings, whitespace runs, entities and partial markers still sanitize the same way")
    func outputs() {
        let crlf = HTMLSanitizer.sanitize("<p>One\r\ntwo\rthree</p>\r\n<p>Four</p>")
        #expect(crlf.plainText == "One\ntwo\nthree\n\nFour")
        let spaces = HTMLSanitizer.sanitize("<p>a  \t b   c</p><p>\td\t</p>")
        #expect(spaces.plainText == "a b c\n\nd")
        let entities = HTMLSanitizer.sanitize("<p>Blåbær &amp; øl &lt;3 &#x1F642; &unknown;</p>")
        #expect(entities.plainText == "Blåbær & øl <3 🙂 &unknown;")
        #expect(HTMLSanitizer.sanitize("<p>Smørrebrød news. Read more</p>").isLikelyPartial)
        #expect(HTMLSanitizer.sanitize("<p>Plain text, continue reading here</p>").isLikelyPartial)
        let long = String(repeating: "ordinary words here ", count: 30)
        #expect(!HTMLSanitizer.sanitize("<p>\(long)</p>").isLikelyPartial)
        #expect(HTMLSanitizer.sanitize("<p>\(long) read more\u{301}</p>").isLikelyPartial == ("\(long.lowercased()) read more\u{301}".contains("read more")))
        let image = HTMLSanitizer.sanitize("<p>\(long)</p><img src=\"HTTPS://img.example/a.jpg\" width=\"600\" height=\"400\">")
        #expect(image.hasRemoteMedia)
        #expect(HTMLSanitizer.sanitize("<p>Line one</p>\n\n<p>Line two</p>").summary == "Line one Line two")
    }
}
