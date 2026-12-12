import Foundation
import Testing
import GwydionCore
@testable import GwydionConnectors

@Suite("FeedDiscovery")
struct FeedDiscoveryTests {
    static let html = """
    <!doctype html>
    <html><head>
      <link rel="stylesheet" type="text/css" href="/style.css">
      <link rel="alternate" type="application/rss+xml" title="Main &amp; RSS" href="/feed.xml">
      <link rel="alternate" type="application/atom+xml" href="https://blog.example.com/atom.xml">
      <link rel="alternate" type="application/feed+json" href="feed.json">
      <link rel="alternate" type="application/rss+xml" href="/feed.xml#duplicate">
      <link rel="alternate" type="application/rss+xml" href="https://BLOG.example.com/feed.xml?utm_source=x">
      <link rel="alternate" type="text/html" hreflang="da" href="/da/">
      <link rel="alternate" type="application/rss+xml" href="http://127.0.0.1/feed">
      <link rel="alternate" type="application/rss+xml" href="https://192.168.1.10/feed">
      <link rel="alternate" type="application/rss+xml" href="https://169.254.169.254/feed">
      <link rel="alternate" type="application/rss+xml" href="javascript:alert(1)">
      <link rel="alternate" type="application/rss+xml" href="http://insecure.example.com/feed">
      <link rel="alternate" type="application/rss+xml">
      <LINK REL='Alternate Home' TYPE='application/atom+xml; charset=utf-8' HREF='/comments.atom'>
      <link type="application/rss+xml" rel=alternate href=/unquoted.rss>
    </head><body><a rel="alternate" type="application/rss+xml" href="/not-a-link-tag.xml">x</a></body></html>
    """

    @Test("Finds supported rel=alternate feeds, resolves relative hrefs, dedupes and keeps document order")
    func discovers() throws {
        let base = try #require(URL(string: "https://blog.example.com/posts/index.html"))
        let feeds = FeedDiscovery.discover(inHTML: Self.html, baseURL: base)
        #expect(feeds.map(\.url.absoluteString) == [
            "https://blog.example.com/feed.xml",
            "https://blog.example.com/atom.xml",
            "https://blog.example.com/posts/feed.json",
            "https://blog.example.com/comments.atom",
            "https://blog.example.com/unquoted.rss",
        ])
        #expect(feeds.map(\.provider) == [.rss, .atom, .jsonFeed, .atom, .rss])
        #expect(feeds.first?.title == "Main & RSS")
        #expect(feeds[1].title == nil)
    }

    @Test("Private, local, insecure and script URLs are never returned under the default policy")
    func rejectsUnsafe() throws {
        let base = try #require(URL(string: "https://blog.example.com/"))
        let hosts = FeedDiscovery.discover(inHTML: Self.html, baseURL: base).compactMap { $0.url.host }
        #expect(!hosts.contains("127.0.0.1"))
        #expect(!hosts.contains("192.168.1.10"))
        #expect(!hosts.contains("169.254.169.254"))
        #expect(!hosts.contains("insecure.example.com"))
    }

    @Test("A permissive policy admits local and http feeds")
    func permissivePolicy() throws {
        let base = try #require(URL(string: "https://blog.example.com/"))
        let feeds = FeedDiscovery.discover(
            inHTML: Self.html,
            baseURL: base,
            policy: URLSafetyPolicy(allowLocalSources: true, allowInsecureHTTP: true)
        )
        let urls = feeds.map(\.url.absoluteString)
        #expect(urls.contains("http://127.0.0.1/feed"))
        #expect(urls.contains("https://192.168.1.10/feed"))
        #expect(urls.contains("http://insecure.example.com/feed"))
        #expect(!urls.contains { $0.hasPrefix("javascript") })
    }

    @Test("Escaped hrefs are decoded, as browsers do (query strings with &amp;)")
    func decodesEscapedHrefs() throws {
        let base = try #require(URL(string: "https://wiki.example/"))
        let html = #"<link rel="alternate" type="application/atom+xml" href="/w/api.php?action=featuredfeed&amp;feed=potd&#38;feedformat=atom">"#
        #expect(FeedDiscovery.discover(inHTML: html, baseURL: base).map(\.url.absoluteString) == [
            "https://wiki.example/w/api.php?action=featuredfeed&feed=potd&feedformat=atom",
        ])
    }

    @Test("Pages without feed links yield nothing")
    func empty() throws {
        let base = try #require(URL(string: "https://example.com/"))
        #expect(FeedDiscovery.discover(inHTML: "<html><head><title>x</title></head></html>", baseURL: base).isEmpty)
        #expect(FeedDiscovery.discover(inHTML: "", baseURL: base).isEmpty)
    }
}

@Suite("OPMLCodec")
struct OPMLCodecTests {
    static let opml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <opml version="2.0">
      <head><title>Subscriptions</title></head>
      <body>
        <outline text="Tech">
          <outline text="Swift" title="Swift">
            <outline type="rss" text="Swift Blog" xmlUrl="https://swift.org/atom.xml" htmlUrl="https://swift.org/"/>
          </outline>
          <outline type="atom" text="Tech Feed" xmlUrl="https://tech.example.com/feed.atom"/>
        </outline>
        <outline type="rss" text="Loose" xmlUrl="https://loose.example.com/rss"/>
        <outline type="rss" text="Dup" xmlUrl="HTTPS://Loose.Example.com/rss?utm_source=opml#x"/>
        <outline type="rss" text="Local" xmlUrl="http://192.168.0.2/feed"/>
        <outline type="rss" text="Metadata" xmlUrl="https://169.254.169.254/feed"/>
        <outline type="rss" text="JS" xmlUrl="javascript:alert(1)"/>
        <outline type="rss" text="Creds" xmlUrl="https://user:pass@example.com/feed"/>
        <outline type="json" title="Json &amp; Friends" xmlUrl="https://j.example.com/feed.json" htmlUrl="javascript:alert(2)"/>
        <outline text="Empty folder"></outline>
        <outline type="rss" text="  " xmlUrl="https://untitled.example.com/rss"/>
      </body>
    </opml>
    """

    @Test("Parses nested groups using the innermost folder name")
    func nestedGroups() throws {
        let result = try OPMLCodec.parse(data: Data(Self.opml.utf8))
        let byTitle = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.title, $0) })
        #expect(byTitle["Swift Blog"]?.groupName == "Swift")
        #expect(byTitle["Swift Blog"]?.siteURL?.absoluteString == "https://swift.org/")
        #expect(byTitle["Tech Feed"]?.groupName == "Tech")
        #expect(byTitle["Tech Feed"]?.provider == .atom)
        #expect(byTitle["Loose"]?.groupName == "General")
        #expect(byTitle["Loose"]?.provider == .rss)
    }

    @Test("Dedupes canonical URLs and counts rejected unsafe URLs")
    func dedupeAndReject() throws {
        let result = try OPMLCodec.parse(data: Data(Self.opml.utf8))
        #expect(result.entries.map(\.feedURL.absoluteString) == [
            "https://swift.org/atom.xml",
            "https://tech.example.com/feed.atom",
            "https://loose.example.com/rss",
            "https://j.example.com/feed.json",
            "https://untitled.example.com/rss",
        ])
        #expect(result.duplicateCount == 1)
        #expect(result.rejectedCount == 4)
    }

    @Test("Prefers title over text, decodes entities, drops unsafe htmlUrl, falls back for blank titles")
    func attributes() throws {
        let result = try OPMLCodec.parse(data: Data(Self.opml.utf8))
        let json = try #require(result.entries.first { $0.feedURL.host == "j.example.com" })
        #expect(json.title == "Json & Friends")
        #expect(json.provider == .jsonFeed)
        #expect(json.siteURL == nil)
        let untitled = try #require(result.entries.first { $0.feedURL.host == "untitled.example.com" })
        #expect(untitled.title == "Untitled Feed")
    }

    @Test("Entity declarations are rejected")
    func rejectsEntities() {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE opml [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <opml version="2.0"><body><outline text="&xxe;" xmlUrl="https://example.com/feed"/></body></opml>
        """
        let error = #expect(throws: GwydionError.self) { try OPMLCodec.parse(data: Data(xml.utf8)) }
        #expect(isMalformed(error))
    }

    @Test("Non-OPML or broken documents are malformed", arguments: [
        "<rss version=\"2.0\"><channel/></rss>",
        "<opml><body><outline",
        "",
    ])
    func malformed(_ xml: String) {
        let error = #expect(throws: GwydionError.self) { try OPMLCodec.parse(data: Data(xml.utf8)) }
        #expect(isMalformed(error))
    }

    @Test("Local-source policy admits private feeds")
    func localPolicy() throws {
        let result = try OPMLCodec.parse(
            data: Data(Self.opml.utf8),
            policy: URLSafetyPolicy(allowLocalSources: true, allowInsecureHTTP: true)
        )
        #expect(result.entries.contains { $0.feedURL.absoluteString == "http://192.168.0.2/feed" })
        #expect(result.rejectedCount == 2)
    }

    @Test("Export then parse round-trips titles, groups and URLs with XML escaping")
    func roundTrip() throws {
        let sources = [
            Source(
                id: "s1",
                feedURL: try #require(URL(string: "https://a.example.com/feed?x=1&y=2")),
                siteURL: URL(string: "https://a.example.com/?q=a&b=c"),
                title: "Tom & Jerry <Daily> \"Quotes\" 'Apos'",
                groupName: "News & <Views>"
            ),
            Source(id: "s2", feedURL: try #require(URL(string: "https://b.example.com/atom.xml")), title: "beta", groupName: "Alpha"),
            Source(id: "s3", feedURL: try #require(URL(string: "https://c.example.com/rss")), title: "Alpha feed", groupName: "Alpha"),
        ]
        let exported = OPMLCodec.export(sources: sources, title: "My <Subs> & more")
        #expect(exported.contains("Tom &amp; Jerry &lt;Daily&gt; &quot;Quotes&quot; &apos;Apos&apos;"))
        #expect(exported.contains("https://a.example.com/feed?x=1&amp;y=2"))
        #expect(exported.contains("<title>My &lt;Subs&gt; &amp; more</title>"))
        #expect(!exported.contains("<Daily>"))

        let parsed = try OPMLCodec.parse(data: Data(exported.utf8))
        #expect(parsed.rejectedCount == 0)
        #expect(parsed.duplicateCount == 0)
        // Groups sorted by name, sources by title within a group.
        #expect(parsed.entries.map(\.title) == ["Alpha feed", "beta", "Tom & Jerry <Daily> \"Quotes\" 'Apos'"])
        #expect(parsed.entries.map(\.groupName) == ["Alpha", "Alpha", "News & <Views>"])
        let first = try #require(parsed.entries.last)
        #expect(first.feedURL.absoluteString == "https://a.example.com/feed?x=1&y=2")
        #expect(first.siteURL?.absoluteString == "https://a.example.com/?q=a&b=c")
    }

    @Test("Exporting no sources yields a valid empty OPML document")
    func emptyExport() throws {
        let exported = OPMLCodec.export(sources: [])
        let parsed = try OPMLCodec.parse(data: Data(exported.utf8))
        #expect(parsed.entries.isEmpty)
    }
}
