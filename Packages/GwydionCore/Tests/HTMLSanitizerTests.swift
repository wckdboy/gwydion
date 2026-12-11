import Foundation
import Testing
@testable import GwydionCore

@Suite("HTMLSanitizer")
struct HTMLSanitizerTests {
    @Test("Script, style, iframe and other active blocks are removed with their payloads", arguments: [
        "<script>alert('pwned')</script>",
        "<SCRIPT type=\"text/javascript\">alert('pwned')</SCRIPT>",
        "<script src=\"https://evil.example/x.js\"></script>",
        "<style>body { background: url(pwned) }</style>",
        "<iframe src=\"https://evil.example\">pwned</iframe>",
        "<object data=\"x.swf\">pwned</object>",
        "<embed src=\"pwned.swf\">",
        "<form action=\"https://evil.example\"><input name=\"pwned\"></form>",
        "<noscript>pwned</noscript>",
        "<svg onload=\"alert(1)\"><text>pwned</text></svg>",
        "<canvas>pwned</canvas>",
    ])
    func removesDangerousBlocks(_ payload: String) {
        let result = HTMLSanitizer.sanitize("<p>Before</p>\(payload)<p>After</p>")
        #expect(result.plainText.contains("Before"))
        #expect(result.plainText.contains("After"))
        #expect(!result.plainText.lowercased().contains("pwned"))
        #expect(!result.plainText.contains("alert"))
        #expect(!result.plainText.contains("<"))
    }

    @Test("Event handler attributes and javascript: URLs never reach plain text")
    func removesEventHandlers() {
        let html = """
        <p onclick="steal()">Click <a href="javascript:alert(1)" onmouseover="alert(2)">here</a></p>
        <img src="x" onerror="alert(document.cookie)">
        <div style="background:url(javascript:alert(3))">Text</div>
        """
        let result = HTMLSanitizer.sanitize(html)
        #expect(result.plainText.contains("Click here"))
        #expect(result.plainText.contains("Text"))
        for needle in ["onclick", "onerror", "onmouseover", "javascript", "alert", "steal", "style"] {
            #expect(!result.plainText.contains(needle), "found '\(needle)' in \(result.plainText)")
        }
    }

    @Test("HTML comments are removed")
    func removesComments() {
        let result = HTMLSanitizer.sanitize("<p>Visible<!-- hidden <script>x</script> comment --> text</p>")
        #expect(result.plainText == "Visible text")
    }

    @Test("Named and numeric entities are decoded")
    func decodesEntities() {
        let result = HTMLSanitizer.sanitize(
            "<p>Fish &amp; Chips &mdash; &ldquo;quoted&rdquo; &#39;x&#39; &#x1F600; &#8212; a&nbsp;b &lt;tag&gt; &hellip;</p>"
        )
        #expect(result.plainText == "Fish & Chips — “quoted” 'x' 😀 — a b <tag> …")
    }

    @Test("Entities are decoded exactly once (no double-decoding of &amp;lt;)")
    func doesNotDoubleDecode() {
        #expect(HTMLSanitizer.decodeHTMLEntities("Use &amp;lt;br&amp;gt; tags") == "Use &lt;br&gt; tags")
        #expect(HTMLSanitizer.decodeHTMLEntities("&amp;amp;") == "&amp;")
        #expect(HTMLSanitizer.decodeHTMLEntities("&amp;#39;") == "&#39;")
    }

    @Test("Invalid numeric entities are left untouched")
    func invalidNumericEntities() {
        #expect(HTMLSanitizer.decodeHTMLEntities("&#xD800; &#99999999999;") == "&#xD800; &#99999999999;")
    }

    @Test("Paragraph, line-break and list structure is preserved as text breaks")
    func preservesStructure() {
        let result = HTMLSanitizer.sanitize("<p>One</p><p>Two<br>Three</p><ul><li>A</li><li>B</li></ul>")
        #expect(result.plainText == "One\n\nTwo\nThree\n\n• A\n\n• B")
    }

    @Test("Whitespace is collapsed and trimmed")
    func collapsesWhitespace() {
        let result = HTMLSanitizer.sanitize("  <p>  lots   of\t\tspace  </p>\n\n\n\n<p>next</p>  ")
        #expect(result.plainText == "lots of space\n\nnext")
    }

    @Test("1x1 tracking pixels are counted and do not count as remote media")
    func detectsTrackingPixels() {
        let html = """
        <p>Newsletter body</p>
        <img src="https://track.example.com/open?id=123" width="1" height="1" alt="">
        <img src='https://stats.example.com/p.gif' width='1' height='1'>
        <img src="https://example.com/pixel.gif" style="display:none">
        """
        let result = HTMLSanitizer.sanitize(html)
        #expect(result.strippedTrackingPixels == 3)
        #expect(result.hasRemoteMedia == false)
        #expect(result.plainText == "Newsletter body")
    }

    @Test("Remote images set hasRemoteMedia")
    func flagsRemoteMedia() {
        let result = HTMLSanitizer.sanitize("<p>Photo</p><img src=\"https://cdn.example.com/photo.jpg\" width=\"640\" height=\"480\">")
        #expect(result.hasRemoteMedia)
        #expect(result.strippedTrackingPixels == 0)
    }

    @Test("Relative/data images are not remote media")
    func localImagesAreNotRemote() {
        let result = HTMLSanitizer.sanitize("<p>Photo</p><img src=\"/local.png\"><img src=\"data:image/png;base64,AAAA\">")
        #expect(!result.hasRemoteMedia)
    }

    @Test("Short or teaser bodies are flagged as likely partial")
    func detectsPartial() {
        let long = String(repeating: "Complete sentence with enough words. ", count: 12)
        #expect(HTMLSanitizer.sanitize("<p>Short teaser</p>").isLikelyPartial)
        #expect(!HTMLSanitizer.sanitize("<p>\(long)</p>").isLikelyPartial)
        #expect(HTMLSanitizer.sanitize("<p>\(long) Continue reading</p>").isLikelyPartial)
        #expect(HTMLSanitizer.sanitize("<p>\(long) Read more</p>").isLikelyPartial)
        #expect(HTMLSanitizer.sanitize("<p>\(long)...</p>").isLikelyPartial)
        #expect(HTMLSanitizer.sanitize("<p>\(long)&hellip;</p>").isLikelyPartial)
    }

    @Test("Summary is a single line capped near 220 characters on a word boundary")
    func summaryTruncation() {
        let words = Array(repeating: "word", count: 100).joined(separator: " ")
        let result = HTMLSanitizer.sanitize("<p>\(words)</p><p>second paragraph</p>")
        #expect(result.summary.count <= 221)
        #expect(result.summary.hasSuffix("…"))
        #expect(!result.summary.contains("\n"))
        #expect(!result.summary.contains("wor…"))

        let short = HTMLSanitizer.sanitize("<p>One</p><p>Two</p>")
        #expect(short.summary == "One Two")
    }

    @Test("Empty input produces empty output")
    func emptyInput() {
        let result = HTMLSanitizer.sanitize("")
        #expect(result.plainText.isEmpty)
        #expect(result.summary.isEmpty)
        #expect(!result.hasRemoteMedia)
        #expect(result.isLikelyPartial)
    }
}

@Suite("Sanitizer combined dangerous-tag pass")
struct SanitizerCombinedPassTests {
    @Test(arguments: [
        "<p>ok</p><SCRIPT type='x'>evil()</SCRIPT><style>.a{}</style><iframe src='https://x.example'>frame</iframe>",
        "<svg><script>evil()</script><circle/></svg><p>ok</p>",
        "<p>ok</p><script>evil()",
        "<object data='x'><embed src='y'>evil()</object><p>ok</p>",
        "<form action='https://x.example'><input name=a>evil()</form><p>ok</p>",
        "<noscript>evil()</noscript><p>ok</p></script>",
    ])
    func removesDangerousContentButKeepsProse(html: String) {
        let result = HTMLSanitizer.sanitize(html)
        #expect(!result.plainText.contains("evil"))
        #expect(result.plainText.contains("ok"))
        #expect(!result.plainText.contains("<"))
    }
}
