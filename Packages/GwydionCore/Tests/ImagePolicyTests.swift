import Foundation
import Testing
@testable import GwydionCore

// Issue #16: which image references may become displayable attachments.

@Suite("Image reference policy")
struct ImageReferencePolicyTests {
    @Test("Ordinary https images pass", arguments: [
        "https://cdn.example.com/photo.jpg",
        "https://example.com/uploads/2026/12/pixel-art-cat.png",
        "https://example.com/opening-night.gif",
        "https://images.example.org/p/1200x630/cover.webp?w=1200",
    ])
    func passes(_ raw: String) {
        #expect(ImageReferencePolicy.displayableURL(URL(string: raw)) != nil)
    }

    @Test("Non-https, data, credentialed and hostless references are dropped", arguments: [
        "http://cdn.example.com/photo.jpg",
        "data:image/gif;base64,R0lGODlhAQABAAAAACw=",
        "ftp://cdn.example.com/photo.jpg",
        "https://user:pw@cdn.example.com/photo.jpg",
        "javascript:alert(1)",
    ])
    func dropsUnsafe(_ raw: String) {
        #expect(ImageReferencePolicy.displayableURL(URL(string: raw)) == nil)
    }

    @Test("Well-known tracking pixels are dropped", arguments: [
        "https://feeds.feedburner.com/~r/example/~4/abc123",
        "https://feeds.feedburner.com/~ff/example?d=yIl2AUoC8zA",
        "https://pixel.wp.com/b.gif?host=example.com",
        "https://stats.wordpress.com/g.gif?blog=1",
        "https://example.us1.list-manage.com/track/open.php?u=1",
        "https://ad.doubleclick.net/ddm/activity/src=1",
        "https://www.google-analytics.com/collect?v=1",
        "https://www.facebook.com/tr?id=1&ev=PageView",
        "https://news.example.com/pixel?id=42",
        "https://news.example.com/t/pixel.gif",
        "https://news.example.com/img/1x1.gif",
        "https://news.example.com/spacer_1x1.png",
        "https://mail.example.com/e/open.gif?u=7",
        "https://cdn.example.com/blank.gif",
        "https://cdn.example.com/beacon/abc.png",
    ])
    func dropsTrackers(_ raw: String) {
        #expect(ImageReferencePolicy.displayableURL(URL(string: raw)) == nil, "\(raw)")
    }

    @Test("Images declared 3 px or smaller in either dimension are dropped")
    func dropsTinyDeclaredSizes() {
        let url = URL(string: "https://cdn.example.com/photo.jpg")
        #expect(ImageReferencePolicy.displayableURL(url, width: 1, height: 1) == nil)
        #expect(ImageReferencePolicy.displayableURL(url, width: 3, height: 300) == nil)
        #expect(ImageReferencePolicy.displayableURL(url, width: 600, height: 2) == nil)
        #expect(ImageReferencePolicy.displayableURL(url, width: 0, height: nil) == nil)
        #expect(ImageReferencePolicy.displayableURL(url, width: 4, height: 4) != nil)
        #expect(ImageReferencePolicy.displayableURL(url, width: nil, height: nil) != nil)
    }

    @Test("HTML references resolve against the item URL before the policy applies")
    func resolvesRelative() {
        let base = URL(string: "https://blog.example.com/posts/1")
        let relative = HTMLImageReference(source: "/media/a.jpg", altText: nil, width: nil, height: nil)
        #expect(relative.displayableURL(relativeTo: base)?.absoluteString == "https://blog.example.com/media/a.jpg")
        let insecureBase = URL(string: "http://blog.example.com/posts/1")
        #expect(relative.displayableURL(relativeTo: insecureBase) == nil)
        let data = HTMLImageReference(source: " data:image/png;base64,AAAA", altText: nil, width: nil, height: nil)
        #expect(data.displayableURL(relativeTo: base) == nil)
    }
}

@Suite("HTMLSanitizer image references")
struct HTMLSanitizerImageTests {
    @Test("Collects img src, alt and declared size in document order, decoding entities")
    func collects() {
        let html = """
        <p>Intro</p>
        <img src="https://cdn.example.com/a.jpg?w=1&amp;h=2" alt="A &amp; B" width="640" height="480px">
        <p>More</p>
        <img src='/relative.png' alt=''>
        """
        let images = HTMLSanitizer.sanitize(html).images
        #expect(images == [
            HTMLImageReference(source: "https://cdn.example.com/a.jpg?w=1&h=2", altText: "A & B", width: 640, height: 480),
            HTMLImageReference(source: "/relative.png", altText: nil, width: nil, height: nil),
        ])
    }

    @Test("Falls back to data-src, then the first srcset candidate, when src is missing or a placeholder")
    func lazyAndSrcset() {
        let html = """
        <img src="data:image/gif;base64,R0lGOD" data-src="https://cdn.example.com/lazy.jpg">
        <img srcset="https://cdn.example.com/s-480.jpg 480w, https://cdn.example.com/s-960.jpg 960w" width="100%">
        """
        let images = HTMLSanitizer.sanitize(html).images
        #expect(images.map(\.source) == ["https://cdn.example.com/lazy.jpg", "https://cdn.example.com/s-480.jpg"])
        #expect(images[1].width == nil, "percentages are not pixel sizes")
    }

    @Test("Tracking pixels and images inside removed blocks are not collected")
    func excludesPixelsAndRemovedBlocks() {
        let html = """
        <p>Body</p>
        <img src="https://news.example.com/real.jpg">
        <img src="https://pixel.wp.com/g.gif?x=1">
        <img src="https://cdn.example.com/x.gif" width="1" height="1">
        <img src="https://cdn.example.com/line.png" height="2">
        <noscript><img src="https://cdn.example.com/noscript.jpg"></noscript>
        <!-- <img src="https://cdn.example.com/comment.jpg"> -->
        <img src="https://news.example.com/real.jpg">
        """
        let result = HTMLSanitizer.sanitize(html)
        #expect(result.images.map(\.source) == ["https://news.example.com/real.jpg"], "duplicates collapse")
        #expect(result.strippedTrackingPixels == 3)
        #expect(result.hasRemoteMedia)
    }

    @Test("At most maxImageReferences references are kept")
    func capped() {
        let html = (0..<40).map { "<img src=\"https://cdn.example.com/\($0).jpg\">" }.joined()
        #expect(HTMLSanitizer.sanitize(html).images.count == HTMLSanitizer.maxImageReferences)
    }
}

@Suite("Attachment image helpers")
struct AttachmentImageHelperTests {
    @Test("Thumbnail source prefers the preview; aspect ratio needs both dimensions")
    func helpers() {
        let full = URL(string: "https://cdn.example.com/full.jpg")!
        let preview = URL(string: "https://cdn.example.com/small.jpg")!
        let a = Attachment(id: "a", itemID: "i", mediaURL: full, previewURL: preview, width: 1600, height: 900)
        #expect(a.thumbnailSourceURL == preview)
        #expect(a.aspectRatio == 1600.0 / 900.0)
        let b = Attachment(id: "b", itemID: "i", mediaURL: full, width: 10)
        #expect(b.thumbnailSourceURL == full && b.aspectRatio == nil)
    }

    @Test("primaryImage is the first image attachment, skipping other kinds")
    func primary() {
        let audio = Attachment(id: "1", itemID: "i", mediaURL: URL(string: "https://a.example/ep.mp3")!, kind: .audio)
        let image = Attachment(id: "2", itemID: "i", mediaURL: URL(string: "https://a.example/cover.jpg")!, kind: .image)
        let item = FeedItem(
            id: "i", sourceID: "s", externalID: "e", publishedAt: Date(timeIntervalSince1970: 0),
            ingestedAt: Date(timeIntervalSince1970: 0), title: "t", summary: "", sanitizedBody: "",
            contentHash: "h", attachments: [audio, image]
        )
        #expect(item.primaryImage == image)
        #expect(item.imageAttachments == [image])
    }

    @Test("Attachments encoded before issue #16 still decode")
    func legacyCodable() throws {
        let json = #"{"id":"a","itemID":"i","mediaURL":"https://cdn.example.com/a.jpg","kind":"image","altText":"x"}"#
        let decoded = try JSONDecoder().decode(Attachment.self, from: Data(json.utf8))
        #expect(decoded.previewURL == nil && decoded.width == nil && decoded.altText == "x")
    }
}
