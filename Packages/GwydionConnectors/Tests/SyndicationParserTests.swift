import Foundation
import Testing
import GwydionCore
@testable import GwydionConnectors

let parserIngestedAt = Date(timeIntervalSince1970: 1_800_000_000)

func parse(
    _ text: String,
    feedURL: String = "https://example.com/feed.xml",
    sourceID: String = "src_test",
    maxItems: Int = 200
) throws -> ParsedFeed {
    try SyndicationParser.parse(
        data: Data(text.utf8),
        sourceID: sourceID,
        feedURL: URL(string: feedURL)!,
        ingestedAt: parserIngestedAt,
        maxItems: maxItems
    )
}

func isMalformed(_ error: GwydionError?) -> Bool {
    if case .malformed? = error { return true }
    return false
}

// MARK: - Fixtures (synthetic)

let rssFixture = """
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"
     xmlns:content="http://purl.org/rss/1.0/modules/content/"
     xmlns:dc="http://purl.org/dc/elements/1.1/"
     xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>Example &amp; Co</title>
    <link>https://example.com/</link>
    <atom:link href="https://example.com/feed.xml" rel="self" type="application/rss+xml"/>
    <description>Synthetic test feed</description>
    <item>
      <title>First post</title>
      <link>https://example.com/posts/1?utm_source=rss&amp;id=1</link>
      <guid isPermaLink="false">post-1</guid>
      <pubDate>Tue, 10 Nov 2026 09:30:00 +0000</pubDate>
      <dc:creator>Ada Lovelace</dc:creator>
      <description>Short summary</description>
      <content:encoded><![CDATA[<p>Full <b>body</b> text</p><script>alert('x')</script>]]></content:encoded>
      <enclosure url="https://cdn.example.com/ep1.mp3" length="1234" type="audio/mpeg"/>
    </item>
    <item>
      <title>Second &amp; relative</title>
      <link>/posts/2</link>
      <pubDate>Mon, 2 Nov 2026 08:00:00 GMT</pubDate>
      <description>&lt;p&gt;Escaped &lt;em&gt;HTML&lt;/em&gt; description&lt;/p&gt;</description>
    </item>
  </channel>
</rss>
"""

let atomFixture = """
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Atom Example</title>
  <link rel="self" href="https://example.org/feed.atom"/>
  <link rel="alternate" type="text/html" href="https://example.org/"/>
  <updated>2026-11-09T10:00:00Z</updated>
  <id>urn:uuid:feed</id>
  <author><name>Feed Author</name></author>
  <entry>
    <title>Atom entry one</title>
    <link rel="self" href="https://example.org/api/entries/1"/>
    <link rel="alternate" type="text/html" href="https://example.org/2026/entry-1"/>
    <link rel="enclosure" type="image/jpeg" href="https://example.org/img/1.jpg" title="Cover"/>
    <id>urn:uuid:1225c695-cfb8-4ebb-aaaa-80da344efa6a</id>
    <published>2026-11-09T08:00:00Z</published>
    <updated>2026-11-09T10:00:00Z</updated>
    <author><name>Grace Hopper</name><email>grace@example.org</email></author>
    <summary>Entry summary</summary>
    <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Hello <em>xhtml</em> world</p><p>Second paragraph</p></div></content>
  </entry>
  <entry>
    <title type="text">Atom entry two</title>
    <link href="/relative/2"/>
    <id>tag:example.org,2026:2</id>
    <updated>2026-11-08T07:00:00+02:00</updated>
    <content type="html">&lt;p&gt;HTML &amp;amp; content&lt;/p&gt;</content>
  </entry>
</feed>
"""

let jsonFeedFixture = """
{
  "version": "https://jsonfeed.org/version/1.1",
  "title": "JSON Example",
  "home_page_url": "https://json.example.net/",
  "feed_url": "https://json.example.net/feed.json",
  "authors": [{"name": "Feed Level"}],
  "items": [
    {
      "id": "j1",
      "url": "/posts/j1?fbclid=zzz",
      "title": "JSON one",
      "content_html": "<p>Hi <img src=\\"https://cdn.example.net/a.png\\"></p>",
      "summary": "Sum",
      "date_published": "2026-11-08T12:00:00+01:00",
      "date_modified": "2026-11-08T13:00:00+01:00",
      "authors": [{"name": "Linus"}, {"name": "Second"}],
      "language": "da",
      "attachments": [
        {"url": "/media/j1.mp4", "mime_type": "video/mp4", "title": "Clip"},
        {"url": "javascript:alert(1)", "mime_type": "text/html"}
      ]
    },
    {
      "id": "j2",
      "content_text": "Plain text body",
      "date_published": "not a date",
      "author": {"name": "Legacy Author"}
    }
  ]
}
"""

@Suite("SyndicationParser – RSS 2.0")
struct RSSParserTests {
    @Test("Parses channel metadata")
    func channel() throws {
        let feed = try parse(rssFixture)
        #expect(feed.provider == .rss)
        #expect(feed.title == "Example & Co")
        #expect(feed.siteURL?.absoluteString == "https://example.com/")
        #expect(feed.items.count == 2)
        #expect(feed.warnings.isEmpty)
    }

    @Test("Parses guid, dc:creator, content:encoded, enclosure and canonical link")
    func firstItem() throws {
        let item = try #require(try parse(rssFixture).items.first)
        #expect(item.externalID == "post-1")
        #expect(item.id == ContentHasher.stableItemID(sourceID: "src_test", externalID: "post-1"))
        #expect(item.sourceID == "src_test")
        #expect(item.title == "First post")
        #expect(item.author == "Ada Lovelace")
        #expect(item.canonicalURL?.absoluteString == "https://example.com/posts/1?id=1")
        #expect(item.publishedAt == Date(timeIntervalSince1970: 1_794_303_000))
        #expect(!item.publishedAtFallback)
        #expect(item.ingestedAt == parserIngestedAt)
        #expect(item.sanitizedBody == "Full body text")
        #expect(!item.sanitizedBody.contains("alert"))
        #expect(item.summary == "Short summary")
        #expect(item.attachments.count == 1)
        #expect(item.attachments.first?.kind == .audio)
        #expect(item.attachments.first?.mediaURL.absoluteString == "https://cdn.example.com/ep1.mp3")
        #expect(item.attachments.first?.itemID == item.id)
        #expect(item.hasRemoteMedia)
        #expect(item.contentHash == ContentHasher.sha256Hex("First post\nFull body text"))
    }

    @Test("Item without guid falls back to resolved link; escaped HTML description is sanitized")
    func secondItem() throws {
        let item = try parse(rssFixture).items[1]
        #expect(item.title == "Second & relative")
        #expect(item.canonicalURL?.absoluteString == "https://example.com/posts/2")
        #expect(item.externalID == "https://example.com/posts/2")
        #expect(item.sanitizedBody == "Escaped HTML description")
        #expect(item.publishedAt == Date(timeIntervalSince1970: 1_793_577_600 + 8 * 3600))
        #expect(item.author == nil)
        #expect(item.attachments.isEmpty)
    }

    @Test("Parsing is deterministic: same bytes produce identical items")
    func deterministic() throws {
        #expect(try parse(rssFixture) == parse(rssFixture))
    }

    @Test("Item without guid or link gets a content-hash external ID")
    func hashExternalID() throws {
        let xml = """
        <rss version="2.0"><channel><title>T</title>
        <item><title>No id</title><description>Body text</description></item>
        </channel></rss>
        """
        let item = try #require(try parse(xml).items.first)
        #expect(item.externalID == ContentHasher.sha256Hex("No id|Body text"))
        #expect(item.canonicalURL == nil)
    }

    @Test("Missing publication date falls back to ingestedAt without warning")
    func missingDate() throws {
        let xml = "<rss version=\"2.0\"><channel><item><guid>a</guid><title>x</title></item></channel></rss>"
        let feed = try parse(xml)
        let item = try #require(feed.items.first)
        #expect(item.publishedAtFallback)
        #expect(item.publishedAt == parserIngestedAt)
        #expect(feed.warnings.isEmpty)
    }

    @Test("Unparseable dates fall back to ingestedAt and emit a warning")
    func unparseableDate() throws {
        let xml = """
        <rss version="2.0"><channel><title>T</title>
        <item><guid>a</guid><title>Bad date</title><pubDate>sometime last week</pubDate></item>
        </channel></rss>
        """
        let feed = try parse(xml)
        let item = try #require(feed.items.first)
        #expect(item.publishedAtFallback)
        #expect(item.publishedAt == parserIngestedAt)
        #expect(feed.warnings.count == 1)
        #expect(feed.warnings.first?.contains("Bad date") == true)
    }

    @Test("maxItems bounds the number of parsed items, keeping document order")
    func maxItems() throws {
        let items = (1...10).map { "<item><guid>g\($0)</guid><title>Item \($0)</title></item>" }.joined()
        let xml = "<rss version=\"2.0\"><channel><title>T</title>\(items)</channel></rss>"
        let feed = try parse(xml, maxItems: 3)
        #expect(feed.items.map(\.externalID) == ["g1", "g2", "g3"])
        #expect(try parse(xml, maxItems: 0).items.isEmpty)
    }

    @Test("Unsafe link schemes are dropped", arguments: [
        "javascript:alert(document.cookie)", "data:text/html;base64,PHNjcmlwdD4=", "file:///etc/passwd", "vbscript:x",
    ])
    func unsafeLinks(_ link: String) throws {
        let xml = """
        <rss version="2.0"><channel><title>T</title>
        <item><guid>a</guid><title>x</title><link>\(link)</link>
        <enclosure url="\(link)" type="image/png"/></item>
        </channel></rss>
        """
        let item = try #require(try parse(xml).items.first)
        #expect(item.canonicalURL == nil)
        #expect(item.attachments.isEmpty)
    }

    @Test("RDF / RSS 1.0 documents are recognised as RSS")
    func rdf() throws {
        let xml = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel rdf:about="https://example.com/"><title>RDF</title><link>https://example.com/</link></channel>
          <item rdf:about="https://example.com/r1"><title>R1</title><link>https://example.com/r1</link><dc:date>2026-11-10T09:30:00Z</dc:date></item>
        </rdf:RDF>
        """
        let feed = try parse(xml)
        #expect(feed.provider == .rss)
        #expect(feed.items.count == 1)
        #expect(feed.items.first?.publishedAt == Date(timeIntervalSince1970: 1_794_303_000))
    }
}

@Suite("SyndicationParser – Atom 1.0")
struct AtomParserTests {
    @Test("Parses feed metadata and prefers rel=alternate for the site URL")
    func feedMetadata() throws {
        let feed = try parse(atomFixture, feedURL: "https://example.org/feed.atom")
        #expect(feed.provider == .atom)
        #expect(feed.title == "Atom Example")
        #expect(feed.siteURL?.absoluteString == "https://example.org/")
        #expect(feed.items.count == 2)
    }

    @Test("Parses id, alternate link, author name, dates, xhtml content and enclosure")
    func firstEntry() throws {
        let item = try parse(atomFixture, feedURL: "https://example.org/feed.atom").items[0]
        #expect(item.externalID == "urn:uuid:1225c695-cfb8-4ebb-aaaa-80da344efa6a")
        #expect(item.title == "Atom entry one")
        #expect(item.canonicalURL?.absoluteString == "https://example.org/2026/entry-1")
        #expect(item.author == "Grace Hopper")
        #expect(item.publishedAt == Date(timeIntervalSince1970: 1_794_182_400 + 8 * 3600))
        #expect(item.updatedAt == Date(timeIntervalSince1970: 1_794_182_400 + 10 * 3600))
        #expect(item.sanitizedBody == "Hello xhtml world\n\nSecond paragraph")
        #expect(item.summary == "Entry summary")
        #expect(item.attachments.map(\.mediaURL.absoluteString) == ["https://example.org/img/1.jpg"])
        #expect(item.attachments.first?.kind == .image)
        #expect(item.attachments.first?.altText == "Cover")
    }

    @Test("Resolves relative links, uses updated when published is absent, decodes html content")
    func secondEntry() throws {
        let item = try parse(atomFixture, feedURL: "https://example.org/feeds/main.atom").items[1]
        #expect(item.canonicalURL?.absoluteString == "https://example.org/relative/2")
        #expect(item.externalID == "tag:example.org,2026:2")
        #expect(item.publishedAt == Date(timeIntervalSince1970: 1_794_182_400 - 24 * 3600 + 5 * 3600))
        #expect(!item.publishedAtFallback)
        #expect(item.sanitizedBody == "HTML & content")
        #expect(item.author == nil, "feed-level author must not leak onto entries")
    }

    @Test("An enclosure link listed before the alternate link is still kept as an attachment")
    func enclosureBeforeAlternate() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>T</title>
          <entry>
            <id>e1</id><title>Podcast</title>
            <link rel="enclosure" type="audio/mpeg" href="https://example.org/ep.mp3"/>
            <link rel="alternate" href="https://example.org/ep"/>
          </entry>
        </feed>
        """
        let item = try #require(try parse(xml).items.first)
        #expect(item.canonicalURL?.absoluteString == "https://example.org/ep")
        #expect(item.attachments.map(\.mediaURL.absoluteString) == ["https://example.org/ep.mp3"])
    }

    @Test("Nested xhtml markup with scripts is sanitized")
    func xhtmlScript() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>T</title>
          <entry><id>e1</id><title>X</title>
            <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Safe</p><script>alert(1)</script><ul><li>One</li></ul></div></content>
          </entry>
        </feed>
        """
        let item = try #require(try parse(xml).items.first)
        #expect(item.sanitizedBody.contains("Safe"))
        #expect(item.sanitizedBody.contains("• One"))
        #expect(!item.sanitizedBody.contains("alert"))
    }
}

@Suite("SyndicationParser – JSON Feed 1.1")
struct JSONFeedParserTests {
    @Test("Parses feed metadata")
    func metadata() throws {
        let feed = try parse(jsonFeedFixture, feedURL: "https://json.example.net/feed.json")
        #expect(feed.provider == .jsonFeed)
        #expect(feed.title == "JSON Example")
        #expect(feed.siteURL?.absoluteString == "https://json.example.net/")
        #expect(feed.items.count == 2)
    }

    @Test("Parses authors, attachments, relative URLs, language and dates")
    func firstItem() throws {
        let item = try parse(jsonFeedFixture, feedURL: "https://json.example.net/feed.json").items[0]
        #expect(item.externalID == "j1")
        #expect(item.title == "JSON one")
        #expect(item.canonicalURL?.absoluteString == "https://json.example.net/posts/j1")
        #expect(item.author == "Linus")
        #expect(item.language == "da")
        #expect(item.summary == "Sum")
        #expect(item.sanitizedBody == "Hi")
        #expect(item.publishedAt == Date(timeIntervalSince1970: 1_794_182_400 - 24 * 3600 + 11 * 3600))
        #expect(item.updatedAt == Date(timeIntervalSince1970: 1_794_182_400 - 24 * 3600 + 12 * 3600))
        #expect(item.hasRemoteMedia)
        // Declared attachments first, then the inline <img> (issue #16); javascript: is dropped.
        #expect(item.attachments.map(\.mediaURL.absoluteString) == ["https://json.example.net/media/j1.mp4", "https://cdn.example.net/a.png"])
        let attachment = try #require(item.attachments.first)
        #expect(attachment.mediaURL.absoluteString == "https://json.example.net/media/j1.mp4")
        #expect(attachment.kind == .video)
        #expect(attachment.altText == "Clip")
        #expect(item.attachments.last?.kind == .image)
    }

    @Test("JSON Feed 1.0 author object, content_text and unparseable date fallback")
    func secondItem() throws {
        let feed = try parse(jsonFeedFixture, feedURL: "https://json.example.net/feed.json")
        let item = feed.items[1]
        #expect(item.author == "Legacy Author")
        #expect(item.title == "Plain text body")
        #expect(item.sanitizedBody == "Plain text body")
        #expect(item.publishedAtFallback)
        #expect(item.publishedAt == parserIngestedAt)
        #expect(item.canonicalURL == nil)
        #expect(feed.warnings.count == 1)
    }

    @Test("maxItems bounds JSON Feed items")
    func maxItems() throws {
        let feed = try parse(jsonFeedFixture, maxItems: 1)
        #expect(feed.items.map(\.externalID) == ["j1"])
    }

    @Test("Leading whitespace before JSON is tolerated")
    func leadingWhitespace() throws {
        let feed = try parse("\n  \t" + jsonFeedFixture)
        #expect(feed.provider == .jsonFeed)
    }

    /// JSON Feed 1.1: "If an id is presented as a number or other type, a JSON Feed reader must
    /// coerce it to a string." One numeric id must not make the whole feed unreadable.
    @Test("Numeric item ids are coerced to strings")
    func numericID() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"T","items":[
          {"id":12345,"content_text":"numeric"},{"id":"ok","content_text":"string"}]}
        """
        let feed = try parse(json)
        #expect(feed.items.map(\.externalID) == ["12345", "ok"])
    }

    @Test("Unsafe item URLs are dropped")
    func unsafeURL() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"T","items":[
          {"id":"x","url":"javascript:alert(1)","content_text":"t"}]}
        """
        #expect(try parse(json).items.first?.canonicalURL == nil)
    }
}

@Suite("SyndicationParser – malformed and hostile input")
struct MalformedFeedTests {
    @Test("Malformed or unrecognised documents throw GwydionError.malformed", arguments: [
        "<rss version=\"2.0\"><channel><item><title>Unclosed",
        "<html><body><p>Not a feed</p></body></html>",
        "",
        "   ",
        "plain text",
        "{ not json",
        "{\"version\": \"1.0\", \"items\": []}",
        "{\"title\": \"missing version\"}",
        "{\"version\": \"https://jsonfeed.org/version/1.1\", \"items\": {\"id\": \"not-an-array\"}}",
    ])
    func malformed(_ input: String) {
        let error = #expect(throws: GwydionError.self) { try parse(input) }
        #expect(isMalformed(error), "got \(String(describing: error))")
    }

    @Test("External entity (XXE) declarations are rejected")
    func xxe() {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE rss [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <rss version="2.0"><channel><title>&xxe;</title></channel></rss>
        """
        let error = #expect(throws: GwydionError.self) { try parse(xml) }
        #expect(isMalformed(error))
    }

    @Test("Entity-expansion (billion laughs) payloads are rejected")
    func billionLaughs() {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE lolz [
          <!ENTITY lol "lol">
          <!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
          <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">
        ]>
        <rss version="2.0"><channel><title>&lol3;</title></channel></rss>
        """
        let error = #expect(throws: GwydionError.self) { try parse(xml) }
        #expect(isMalformed(error))
    }

    @Test("Entity declarations are rejected even when they appear after the first 4 KB")
    func entityPastPrefix() {
        let padding = "<!-- " + String(repeating: "x", count: 8_192) + " -->"
        let xml = """
        <?xml version="1.0"?>
        \(padding)
        <!DOCTYPE rss [<!ENTITY late SYSTEM "https://169.254.169.254/latest/meta-data/">]>
        <rss version="2.0"><channel><title>&late;</title></channel></rss>
        """
        #expect(xml.utf8.count > 8_192)
        let error = #expect(throws: GwydionError.self) { try parse(xml) }
        #expect(isMalformed(error))
    }

    @Test("Entity markers deep inside the body are rejected too")
    func entityDeepInBody() {
        let items = (1...200).map { "<item><guid>g\($0)</guid><title>Item \($0)</title></item>" }.joined()
        let xml = """
        <rss version="2.0"><channel><title>T</title>\(items)
        <item><guid>z</guid><description><![CDATA[<!ENTITY sneaky "x">]]></description></item>
        </channel></rss>
        """
        #expect(xml.utf8.count > 4_096)
        let error = #expect(throws: GwydionError.self) { try parse(xml) }
        #expect(isMalformed(error))
    }
}

@Suite("FeedDateParser")
struct FeedDateParserTests {
    /// 2026-11-10T09:30:00Z
    static let reference = Date(timeIntervalSince1970: 1_794_303_000)

    @Test("Parses RFC 822/1123 and ISO 8601 variants", arguments: [
        "Tue, 10 Nov 2026 09:30:00 +0000",
        "Tue, 10 Nov 2026 09:30:00 GMT",
        "Tue, 10 Nov 2026 10:30:00 +0100",
        "Tue, 10 Nov 2026 04:30:00 -0500",
        "10 Nov 2026 09:30:00 +0000",
        "Tue, 10 Nov 2026 09:30 +0000",
        "2026-11-10T09:30:00Z",
        "2026-11-10T09:30:00.000Z",
        "2026-11-10T11:30:00+02:00",
        "2026-11-10 09:30:00 +0000",
        "2026-11-10 09:30:00",
        "  2026-11-10T09:30:00Z\n",
    ])
    func parses(_ raw: String) {
        #expect(FeedDateParser.parse(raw) == Self.reference, "\(raw)")
    }

    @Test("Single-digit day RFC 822 dates parse")
    func singleDigitDay() {
        #expect(FeedDateParser.parse("Mon, 2 Nov 2026 00:00:00 +0000") == Date(timeIntervalSince1970: 1_793_577_600))
    }

    @Test("Fractional seconds are preserved")
    func fractional() throws {
        let date = try #require(FeedDateParser.parse("2026-11-10T09:30:00.250Z"))
        #expect(abs(date.timeIntervalSince(Self.reference) - 0.25) < 0.001)
    }

    @Test("Date-only values parse as midnight UTC")
    func dateOnly() {
        #expect(FeedDateParser.parse("2026-11-02") == Date(timeIntervalSince1970: 1_793_577_600))
    }

    @Test("Empty and garbage inputs yield nil", arguments: [nil, "", "   ", "yesterday", "32/13/2026", "Tue, 99 Foo 2026"] as [String?])
    func garbage(_ raw: String?) {
        #expect(FeedDateParser.parse(raw) == nil)
    }
}
