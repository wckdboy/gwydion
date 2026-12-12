import Foundation
import Testing
@testable import GwydionCore

/// Robustness of the reader sanitizer against hostile feed HTML (issue #52): no crash, bounded time, and no
/// script, style or handler text in the reader text whatever the markup looks like.
@Suite("HTMLSanitizer fuzzing")
struct HTMLSanitizerFuzzTests {
    static let rawTextElements = ["script", "style", "noscript", "iframe"]
    static let blockElements = ["script", "style", "iframe", "object", "embed", "form", "noscript", "svg", "canvas"]

    /// A tag name in random letter case: `ScRIpt`.
    static func randomCase(_ name: String, using rng: inout SeededGenerator) -> String {
        String(name.map { Bool.random(using: &rng) ? Character($0.uppercased()) : $0 })
    }

    /// Attributes an attacker might add: quoted `>`, handlers, newlines, unquoted values.
    static func attributes(using rng: inout SeededGenerator) -> String {
        let options = [
            "", " type=\"text/javascript\"", " data-x=\"a>b\"", " data-y='>'", "\n src=x", " async",
            " onload=\"alert(1)\"", "\t", " a=b c=d", " /",
        ]
        return (0..<Int.random(in: 0...3, using: &rng)).map { _ in options.randomElement(using: &rng)! }.joined()
    }

    /// A closing tag with the spacing HTML allows (`</script >`, `</SCRIPT\n>`).
    static func closing(_ name: String, using rng: inout SeededGenerator) -> String {
        "</" + randomCase(name, using: &rng) + ["", " ", "\n", "\t  "].randomElement(using: &rng)! + ">"
    }

    @Test("Content of a closed dangerous element never reaches the reader text", arguments: 0..<4)
    func closedBlocksAreRemoved(seed: UInt64) {
        var rng = SeededGenerator(seed: 0x5A11_7000 + seed)
        let benign = ["Plain prose. ", "<p>Paragraph</p>", "<b>bold</b> ", "café & tea ", "<br>", "<li>item</li>", "&amp; "]
        for round in 0..<300 {
            var html = ""
            var markers: [String] = []
            for part in 0..<Int.random(in: 1...6, using: &rng) {
                html += benign.randomElement(using: &rng)!
                let name = Self.blockElements.randomElement(using: &rng)!
                let marker = "PAYLOAD\(round)x\(part)"
                markers.append(marker)
                var inner = "alert('\(marker)')"
                if Bool.random(using: &rng) {
                    // Nest another element inside, or a comment that pretends to close the block early.
                    inner = ["<b>\(inner)</b>", "<!-- \(inner) -->", "\(inner)<p>x</p>", "<![CDATA[\(inner)]]>"].randomElement(using: &rng)!
                }
                html += "<" + Self.randomCase(name, using: &rng) + Self.attributes(using: &rng) + ">" + inner
                    + Self.closing(name, using: &rng)
            }
            html += benign.randomElement(using: &rng)!
            let result = HTMLSanitizer.sanitize(html)
            for marker in markers {
                #expect(!result.plainText.contains(marker), "seed \(seed) round \(round): \(html.debugDescription)")
                #expect(!result.summary.contains(marker))
            }
        }
    }

    @Test("An unclosed script, style, noscript or iframe swallows the rest of the document")
    func unclosedRawTextIsRemoved() {
        var rng = SeededGenerator(seed: 0x5A11_7100)
        for round in 0..<400 {
            let name = Self.rawTextElements.randomElement(using: &rng)!
            let html = "Intro <i>text</i> <" + Self.randomCase(name, using: &rng) + Self.attributes(using: &rng)
                + ">var secret\(round) = 1; <p>still script</p>"
            let result = HTMLSanitizer.sanitize(html)
            #expect(result.plainText.hasPrefix("Intro text"))
            #expect(!result.plainText.contains("secret\(round)"), "\(html.debugDescription)")
        }
    }

    @Test("Handler and javascript: attribute values never appear as text")
    func attributeValuesAreNotText() {
        var rng = SeededGenerator(seed: 0x5A11_7200)
        let tags = ["img", "a", "div", "body", "svg", "video", "math", "details", "input"]
        let handlers = ["onerror", "onload", "onclick", "onmouseover", "ontoggle", "href", "src", "style", "formaction"]
        for round in 0..<500 {
            let marker = "HANDLER\(round)"
            let value = ["javascript:\(marker)", "alert(\(marker))", "expression(\(marker))", "data:text/html,\(marker)"]
                .randomElement(using: &rng)!
            let quote = ["\"", "'", ""].randomElement(using: &rng)!
            let html = "Before <" + Self.randomCase(tags.randomElement(using: &rng)!, using: &rng) + " "
                + handlers.randomElement(using: &rng)! + "=" + quote + value + quote + ">After"
            let result = HTMLSanitizer.sanitize(html)
            #expect(!result.plainText.contains(marker), "\(html.debugDescription)")
            for image in result.images {
                // Image references are unvalidated; the display policy must refuse every non-https one.
                if let url = image.displayableURL(relativeTo: URL(string: "https://feed.example/")) {
                    #expect(url.scheme == "https", "\(html.debugDescription)")
                }
            }
        }
    }

    @Test("Mutated documents never crash and keep the result's shape")
    func mutatedDocuments() {
        var rng = SeededGenerator(seed: 0x5A11_7300)
        let seeds = [
            "<p>Hello <b>world</b></p><script>alert(1)</script><img src=\"https://a.example/i.png\" width=\"640\" alt=\"A\">",
            "<div><style>p{}</style><!-- c --><ul><li>One</li><li>Two</li></ul>&amp;&#x41;&#65;&hellip;</div>",
            "<iframe src=//x></iframe><img src=\"https://t.example/pixel.gif\" width=1 height=1><br/>Read more…",
            "<svg><script>x</script></svg><noscript><img src=x></noscript><object data=x></object>text",
        ]
        let dictionary = [
            "<", ">", "</", "/>", "<script>", "</script>", "<!--", "-->", "<img ", " src=", "\"", "'", "&", "&#",
            ";", "&#x110000;", "&#xD800;", "<style", "<li>", "<br>", "\u{0}", "\r\n", "\u{FFFD}", "😀", "ſ",
        ]
        for round in 0..<2_000 {
            let html = Fuzz.mutate(seeds.randomElement(using: &rng)!, dictionary: dictionary, using: &rng)
            let result = HTMLSanitizer.sanitize(html)
            #expect(result.summary.count <= 221, "round \(round)")
            #expect(result.images.count <= HTMLSanitizer.maxImageReferences)
            #expect(!result.plainText.contains("\r"))
            #expect(!result.plainText.hasPrefix(" ") && !result.plainText.hasSuffix("\n"))
            for image in result.images {
                #expect(!image.source.isEmpty && !image.source.lowercased().hasPrefix("data:"))
            }
        }
    }

    @Test("Random bytes, including invalid UTF-8, are handled")
    func randomBytes() {
        var rng = SeededGenerator(seed: 0x5A11_7400)
        for _ in 0..<500 {
            let bytes = (0..<Int.random(in: 0...512, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let result = HTMLSanitizer.sanitize(String(decoding: bytes, as: UTF8.self))
            #expect(result.summary.count <= 221)
        }
    }

    @Test("Numeric references never decode to NUL, surrogates or values beyond Unicode")
    func numericReferences() {
        var rng = SeededGenerator(seed: 0x5A11_7500)
        for _ in 0..<2_000 {
            let value = [UInt64.random(in: 0...0x11_0000, using: &rng), UInt64.random(in: 0xD800...0xDFFF, using: &rng),
                         UInt64.random(in: 0...UInt64.max, using: &rng), 0].randomElement(using: &rng)!
            let reference = Bool.random(using: &rng) ? "&#x\(String(value, radix: 16));" : "&#\(value);"
            let decoded = HTMLSanitizer.decodeHTMLEntities(reference)
            if decoded != reference {
                #expect(decoded.unicodeScalars.count == 1)
                let scalar = decoded.unicodeScalars.first!.value
                #expect(scalar != 0 && UInt64(scalar) == value)
            }
        }
        #expect(HTMLSanitizer.decodeHTMLEntities("&#xD800;") == "&#xD800;")
        #expect(HTMLSanitizer.decodeHTMLEntities("&#99999999999999999999;") == "&#99999999999999999999;")
    }

    // MARK: Bounded time (issue #52)

    /// Inputs that made the regex passes quadratic: each start without a terminator after it rescanned the rest
    /// of the text. 20 000 repetitions took 13–32 s each before the fix; linear now.
    static let pathological: [(String, Int)] = [
        ("<script>", 20_000), ("<img src=x ", 20_000), ("<svg>", 20_000), ("<li ", 20_000), ("<!--", 20_000),
        ("<", 100_000), ("<style a='", 20_000), ("<iframe\n", 20_000),
    ]

    @Test("Pathological markup is sanitized in linear time", arguments: pathological.indices)
    func pathologicalMarkupIsFast(index: Int) {
        let (unit, count) = Self.pathological[index]
        let html = "Intro " + String(repeating: unit, count: count)
        let seconds = Fuzz.seconds { HTMLSanitizer.sanitize(html) }
        #expect(seconds < 2, "\(unit.debugDescription) × \(count) took \(seconds) s")
    }

    @Test("A long attribute without a value is parsed in linear time")
    func longAttributeRunIsFast() {
        let tag = "<img " + String(repeating: "a", count: 50_000) + " src=\"https://a.example/i.png\">"
        var references: [HTMLImageReference] = []
        let seconds = Fuzz.seconds { references = HTMLSanitizer.sanitize(tag).images }
        #expect(seconds < 2, "took \(seconds) s")
        #expect(references.map(\.source) == ["https://a.example/i.png"])
        // Beyond ICU's match-stack limit the tag yields no attributes (the image is dropped), still quickly.
        let huge = "<img " + String(repeating: "a", count: 400_000) + " src=x>"
        #expect(Fuzz.seconds { HTMLSanitizer.sanitize(huge) } < 2)
        let unterminated = "<img src=\"" + String(repeating: "b=", count: 100_000) + ">"
        #expect(Fuzz.seconds { HTMLSanitizer.sanitize(unterminated) } < 2)
    }

    @Test("Many dangerous elements stay linear and are all removed")
    func manyClosedBlocks() {
        let html = String(repeating: "keep <script>drop</script> ", count: 20_000)
        var result: SanitizedHTMLResult?
        let seconds = Fuzz.seconds { result = HTMLSanitizer.sanitize(html) }
        #expect(seconds < 2, "took \(seconds) s")
        #expect(result?.plainText.contains("drop") == false)
        #expect(result?.plainText.hasPrefix("keep keep") == true)
    }

    @Test("Attribute names start after a non-name character, as in HTML")
    func attributeNameBoundary() {
        // `1src` is one attribute name in HTML, not `src` (the old pattern read `src` from inside it).
        #expect(HTMLSanitizer.tagAttributes(#"<img 1src="x" -src="y">"#)["src"] == nil)
        #expect(HTMLSanitizer.tagAttributes(#"<img data-src="x" src='y'>"#) == ["data-src": "x", "src": "y"])
        #expect(HTMLSanitizer.tagAttributes(#"<img src="first" src="second">"#)["src"] == "first")
    }
}
