import Foundation
import GwydionCore
import Testing
@testable import GwydionConnectors

// Robustness of every parser that reads untrusted feed, OPML, HTML and social JSON (issue #52): mutated and
// truncated inputs, huge and deeply nested documents, entity expansion and invalid UTF-8 must not crash, must
// finish quickly, and must never yield an unsafe URL.

private let feedURL = URL(string: "https://feeds.example.com/feed.xml")!
private let ingested = Date(timeIntervalSince1970: 1_800_000_000)

/// The security invariants of a parsed item, whatever its input looked like.
private func checkSafe(_ item: FeedItem, _ context: @autoclosure () -> String) {
    if let link = item.canonicalURL {
        #expect(["http", "https"].contains(link.scheme?.lowercased() ?? ""), "\(context())")
        #expect(link.host?.isEmpty == false, "\(context())")
    }
    for attachment in item.attachments {
        let scheme = attachment.mediaURL.scheme?.lowercased() ?? ""
        switch attachment.kind {
        case .image:
            #expect(scheme == "https", "image \(attachment.mediaURL) — \(context())")
        case .video, .audio:
            #expect(MediaReferencePolicy.playableURL(attachment.mediaURL) != nil, "media \(attachment.mediaURL) — \(context())")
        case .link:
            #expect(["http", "https"].contains(scheme), "link \(attachment.mediaURL) — \(context())")
        }
        if let preview = attachment.previewURL {
            #expect(preview.scheme?.lowercased() == "https", "preview \(preview) — \(context())")
        }
    }
}

private func encoded(_ text: String, _ encoding: String.Encoding, bom: [UInt8]) -> Data {
    Data(bom) + (text.data(using: encoding) ?? Data())
}

/// Classic entity expansion ("billion laughs"): ten levels of ten references each.
private let billionLaughs: String = {
    var lines = [#"<?xml version="1.0"?>"#, "<!DOCTYPE lolz [", #"<!ENTITY lol0 "lol">"#]
    for level in 1...9 {
        lines.append("<!ENTITY lol\(level) \"" + String(repeating: "&lol\(level - 1);", count: 10) + "\">")
    }
    lines += ["]>", "<rss version=\"2.0\"><channel><title>&lol9;</title><item><title>&lol9;</title></item></channel></rss>"]
    return lines.joined(separator: "\n")
}()

@Suite("Syndication parser fuzzing")
struct SyndicationParserFuzzTests {
    static let seeds: [String] = [
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>Feed &amp; more</title><link>https://example.com/</link>
        <item><title>One</title><link>https://example.com/1</link><guid>1</guid><pubDate>Tue, 10 Dec 2026 09:00:00 +0000</pubDate>
        <description><![CDATA[<p>Hello <img src="https://img.example.com/a.jpg" width="640"></p><script>x()</script>]]></description>
        <enclosure url="https://cdn.example.com/v.mp4" type="video/mp4" length="1"/><itunes:duration>1:02</itunes:duration>
        <media:group><media:content url="https://cdn.example.com/v.m3u8" medium="video"><media:description>Clip</media:description></media:content>
        <media:thumbnail url="https://img.example.com/t.jpg" width="320" height="180"/></media:group>
        <content:encoded>&lt;p&gt;Body&lt;/p&gt;</content:encoded></item>
        <item><title>Two</title><link>javascript:alert(1)</link><enclosure url="http://127.0.0.1/a.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """,
        """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom"><title type="html">Atom &lt;b&gt;feed&lt;/b&gt;</title>
        <link href="https://example.org/"/><entry><id>tag:example.org,2026:1</id><title>Entry</title>
        <link rel="alternate" href="/posts/1"/><link rel="enclosure" type="audio/mpeg" href="https://cdn.example.org/a.mp3"/>
        <updated>2026-12-10T09:00:00Z</updated><author><name>Ann</name></author>
        <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Hi <img src="data:image/png;base64,AAAA"/></p></div></content>
        <summary>Short</summary></entry></feed>
        """,
        """
        {"version":"https://jsonfeed.org/version/1.1","title":"JSON","home_page_url":"https://example.net/",
         "items":[{"id":1,"url":"https://example.net/1","title":"A","content_html":"<p>x<iframe src=y></iframe></p>",
         "date_published":"2026-12-10T09:00:00Z","image":"https://img.example.net/p.jpg",
         "attachments":[{"url":"https://cdn.example.net/v.mp4","mime_type":"video/mp4","duration_in_seconds":"1:28"},
                        {"url":"file:///etc/passwd","mime_type":"audio/mpeg"}],
         "authors":[{"name":"Bo"}]},{"id":"2","external_url":"http://[::1]/x","content_text":"t"}]}
        """,
    ]

    static let dictionary = [
        "<", ">", "</", "/>", "<item>", "</item>", "<entry>", "<![CDATA[", "]]>", "&amp;", "&#x0;", "&#xD800;", "\"",
        "'", "<!DOCTYPE x>", "<?xml version=\"1.0\"?>", "{", "}", "[", "]", ",", ":", "\"url\":", "null", "1e999",
        "-1", "http://localhost/", "https://[::ffff:127.0.0.1]/", "javascript:", "\u{FEFF}", "\u{0}", "%", "\\u0000",
        "<link>https://10.0.0.1/</link>", "<enclosure url=\"https://169.254.169.254/latest\" type=\"video/mp4\"/>",
    ]

    @Test("Mutated RSS, Atom and JSON feeds never crash and never yield unsafe URLs", arguments: 0..<3)
    func mutatedFeeds(seed: Int) {
        var rng = SeededGenerator(seed: 0xFEED_0000 + UInt64(seed))
        let base = Array(Self.seeds[seed].utf8)
        for round in 0..<700 {
            let data = Data(Fuzz.mutate(base, dictionary: Self.dictionary.map { Array($0.utf8) }, using: &rng))
            do {
                let parsed = try SyndicationParser.parse(data: data, sourceID: "s", feedURL: feedURL, ingestedAt: ingested, maxItems: 50)
                #expect(parsed.items.count <= 50)
                if let site = parsed.siteURL { #expect(["http", "https"].contains(site.scheme ?? "")) }
                for item in parsed.items { checkSafe(item, "seed \(seed) round \(round)") }
            } catch let error as GwydionError {
                guard case .malformed = error else {
                    Issue.record("unexpected error \(error) in seed \(seed) round \(round)")
                    continue
                }
            } catch {
                Issue.record("non-Gwydion error \(error) in seed \(seed) round \(round)")
            }
        }
    }

    @Test("Entity expansion is refused in every encoding")
    func billionLaughsIsRefused() {
        let documents: [(String, Data)] = [
            ("UTF-8", Data(billionLaughs.utf8)),
            ("UTF-16LE", encoded(billionLaughs, .utf16LittleEndian, bom: [0xFF, 0xFE])),
            ("UTF-16BE", encoded(billionLaughs, .utf16BigEndian, bom: [0xFE, 0xFF])),
            ("UTF-16LE, declared", encoded(billionLaughs.replacingOccurrences(of: #"version="1.0"?>"#, with: #"version="1.0" encoding="UTF-16"?>"#), .utf16LittleEndian, bom: [0xFF, 0xFE])),
            ("parameter entity", Data(#"<?xml version="1.0"?><!DOCTYPE r [<!ENTITY % p "<!ENTITY x 'boom'>"> %p;]><rss version="2.0"><channel><title>&x;</title></channel></rss>"#.utf8)),
        ]
        for (label, data) in documents {
            var outcome: Result<ParsedFeed, Error>?
            let seconds = Fuzz.seconds {
                outcome = Result { try SyndicationParser.parse(data: data, sourceID: "s", feedURL: feedURL, ingestedAt: ingested) }
            }
            #expect(seconds < 2, "\(label) took \(seconds) s")
            if case let .success(feed) = outcome {
                Issue.record("\(label): entity declarations were accepted (title length \(feed.title?.count ?? 0))")
            }
        }
    }

    @Test("A UTF-16 feed cannot declare entities (they were expanded before issue #52)")
    func utf16EntityDeclarationIsRefused() {
        let doc = #"<?xml version="1.0"?><!DOCTYPE r [<!ENTITY x "expanded">]><rss version="2.0"><channel><title>&x;</title></channel></rss>"#
        for data in [encoded(doc, .utf16LittleEndian, bom: [0xFF, 0xFE]), encoded(doc, .utf16BigEndian, bom: [0xFE, 0xFF])] {
            #expect(throws: GwydionError.malformed("XML entity declarations (<!ENTITY>) are rejected for security.")) {
                try SyndicationParser.parse(data: data, sourceID: "s", feedURL: feedURL, ingestedAt: ingested)
            }
        }
    }

    @Test("Deep nesting, huge text and many items stay bounded")
    func pathologicalSizes() throws {
        let deep = "<rss version=\"2.0\"><channel>" + String(repeating: "<a>", count: 50_000) + String(repeating: "</a>", count: 50_000) + "</channel></rss>"
        #expect(Fuzz.seconds { _ = try? SyndicationParser.parse(data: Data(deep.utf8), sourceID: "s", feedURL: feedURL, ingestedAt: ingested) } < 3)

        let hugeTitle = "<rss version=\"2.0\"><channel><item><title>" + String(repeating: "A", count: 3_000_000) + "</title></item></channel></rss>"
        #expect(Fuzz.seconds { _ = try? SyndicationParser.parse(data: Data(hugeTitle.utf8), sourceID: "s", feedURL: feedURL, ingestedAt: ingested) } < 3)

        let items = String(repeating: "<item><title>t</title><guid>g</guid></item>", count: 20_000)
        let many = try SyndicationParser.parse(
            data: Data("<rss version=\"2.0\"><channel>\(items)</channel></rss>".utf8), sourceID: "s", feedURL: feedURL, ingestedAt: ingested
        )
        #expect(many.items.count == 200)

        let deepJSON = #"{"version":"https://jsonfeed.org/version/1.1","items":"# + String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000) + "}"
        #expect(throws: GwydionError.self) {
            try SyndicationParser.parse(data: Data(deepJSON.utf8), sourceID: "s", feedURL: feedURL, ingestedAt: ingested)
        }
    }

    @Test("Random bytes are rejected as malformed")
    func randomBytes() {
        var rng = SeededGenerator(seed: 0xFEED_0100)
        for _ in 0..<300 {
            let bytes = (0..<Int.random(in: 0...256, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            #expect(throws: GwydionError.self) {
                try SyndicationParser.parse(data: Data(bytes), sourceID: "s", feedURL: feedURL, ingestedAt: ingested)
            }
        }
    }

    @Test("Feed dates of any shape parse or fall back without crashing")
    func dates() {
        var rng = SeededGenerator(seed: 0xFEED_0200)
        let seeds = ["2026-12-10T09:00:00Z", "Tue, 10 Dec 2026 09:00:00 GMT", "2026-12-10", "99999-99-99T99:99:99Z"]
        for _ in 0..<1_000 {
            let raw = Fuzz.mutate(seeds.randomElement(using: &rng)!, dictionary: ["+", "-", ":", "Z", "9999999999", ".", " "], using: &rng)
            _ = FeedDateParser.parse(raw)
        }
    }
}

@Suite("OPML fuzzing")
struct OPMLFuzzTests {
    static let seed = """
    <?xml version="1.0" encoding="UTF-8"?>
    <opml version="2.0"><head><title>Subs</title></head><body>
    <outline text="Tech" title="Tech">
      <outline type="rss" text="A" title="A" xmlUrl="https://a.example.com/feed" htmlUrl="https://a.example.com/"/>
      <outline type="atom" text="B" xmlUrl="https://b.example.com/atom.xml"/>
      <outline text="Nested"><outline type="rss" text="C" xmlUrl="https://c.example.com/rss"/></outline>
    </outline>
    <outline type="rss" text="Local" xmlUrl="http://192.168.1.1/feed"/>
    </body></opml>
    """

    @Test("Attribute names that differ only in case do not crash the importer")
    func caseVariantAttributes() throws {
        // XML attribute names are case-sensitive, so this is well-formed; the importer matches names
        // case-insensitively and must pick one value instead of trapping on the duplicate key.
        let opml = #"<opml version="2.0"><body><outline text="X" xmlUrl="https://one.example.com/feed" xmlurl="https://two.example.com/feed" XMLURL="https://three.example.com/feed"/></body></opml>"#
        let result = try OPMLCodec.parse(data: Data(opml.utf8))
        #expect(result.entries.count == 1)
        #expect(result.entries.first?.feedURL.host?.hasSuffix(".example.com") == true)
    }

    @Test("Mutated OPML never crashes and imports only safe feed addresses")
    func mutatedOPML() {
        var rng = SeededGenerator(seed: 0x0B11_0000)
        let dictionary = [
            "<outline ", "/>", "</outline>", " xmlUrl=\"", " xmlurl=\"", " XmlUrl=\"", " htmlUrl=\"", "\"", "https://127.0.0.1/",
            "https://[::1]/", "http://example.com/", "javascript:alert(1)", "https://user:pw@example.com/", "&amp;", "<!--",
            "-->", "<", ">", "\u{0}", " title=\"", " text=\"",
        ]
        for round in 0..<1_500 {
            let data = Data(Fuzz.mutate(Array(Self.seed.utf8), dictionary: dictionary.map { Array($0.utf8) }, using: &rng))
            guard let result = try? OPMLCodec.parse(data: data) else { continue }
            for entry in result.entries {
                #expect((try? URLValidator.validateFetchURL(entry.feedURL)) != nil, "round \(round): \(entry.feedURL)")
                if let site = entry.siteURL { #expect(["http", "https"].contains(site.scheme ?? ""), "round \(round)") }
            }
        }
    }

    @Test("Entity expansion is refused in every encoding")
    func billionLaughsIsRefused() {
        let opml = billionLaughs.replacingOccurrences(of: "<rss version=\"2.0\"><channel><title>&lol9;</title><item><title>&lol9;</title></item></channel></rss>",
                                                      with: "<opml version=\"2.0\"><body><outline text=\"&lol9;\" xmlUrl=\"https://a.example.com/f\"/></body></opml>")
        for data in [Data(opml.utf8), encoded(opml, .utf16LittleEndian, bom: [0xFF, 0xFE]), encoded(opml, .utf16BigEndian, bom: [0xFE, 0xFF])] {
            var parsed: OPMLImportResult?
            #expect(Fuzz.seconds { parsed = try? OPMLCodec.parse(data: data) } < 2)
            #expect(parsed == nil, "entity declarations were accepted")
        }
    }

    @Test("A UTF-16 OPML file cannot declare entities (they were expanded before issue #52)")
    func utf16EntityDeclarationIsRefused() {
        let doc = #"<?xml version="1.0"?><!DOCTYPE r [<!ENTITY x "expanded">]><opml version="2.0"><body><outline text="&x;" xmlUrl="https://a.example.com/f"/></body></opml>"#
        for data in [encoded(doc, .utf16LittleEndian, bom: [0xFF, 0xFE]), encoded(doc, .utf16BigEndian, bom: [0xFE, 0xFF])] {
            #expect(throws: GwydionError.malformed("XML entity declarations are rejected in OPML.")) {
                try OPMLCodec.parse(data: data)
            }
        }
    }

    @Test("Deep folder nesting stays bounded")
    func deepNesting() {
        let opml = "<opml version=\"2.0\"><body>" + String(repeating: "<outline text=\"f\">", count: 50_000) + String(repeating: "</outline>", count: 50_000) + "</body></opml>"
        #expect(Fuzz.seconds { _ = try? OPMLCodec.parse(data: Data(opml.utf8)) } < 3)
    }
}

@Suite("Feed discovery fuzzing")
struct FeedDiscoveryFuzzTests {
    static let page = """
    <html><head><title>Blog</title>
    <link rel="alternate" type="application/rss+xml" title="RSS &amp; more" href="/feed.xml">
    <link rel='alternate stylesheet' type='application/atom+xml' href='https://example.com/atom.xml?a=1&amp;b=2'>
    <LINK REL=alternate TYPE="application/feed+json; charset=utf-8" HREF=feed.json>
    <link rel="alternate" type="application/rss+xml" href="https://127.0.0.1/private.xml">
    </head><body><p>x</p></body></html>
    """

    @Test("Mutated pages never crash and discover only safe feed addresses")
    func mutatedPages() {
        var rng = SeededGenerator(seed: 0xD15C_0000)
        let base = URL(string: "https://example.com/blog/")!
        let dictionary = [
            "<link ", ">", " rel=alternate", " type=\"application/rss+xml\"", " href=\"", "\"", "'", "&#49;27.0.0.1",
            "https:&#x2F;&#x2F;localhost/", "//[::1]/", "javascript:", "http://example.com/", "&amp;", "=", "<", "\u{0}",
        ]
        for round in 0..<1_500 {
            let html = Fuzz.mutate(Self.page, dictionary: dictionary, using: &rng)
            for feed in FeedDiscovery.discover(inHTML: html, baseURL: base) {
                #expect((try? URLValidator.validateFetchURL(feed.url)) != nil, "round \(round): \(feed.url)")
            }
        }
    }

    @Test("Entity-encoded private addresses are decoded before the safety check")
    func encodedPrivateAddresses() {
        let html = """
        <link rel="alternate" type="application/rss+xml" href="https://&#49;27.0.0.1/a.xml">
        <link rel="alternate" type="application/rss+xml" href="https:&#x2F;&#x2F;localhost/b.xml">
        <link rel="alternate" type="application/rss+xml" href="https://&#x5B;::1&#x5D;/c.xml">
        """
        #expect(FeedDiscovery.discover(inHTML: html, baseURL: URL(string: "https://example.com/")!).isEmpty)
    }

    @Test("Unterminated link tags are scanned in linear time")
    func unterminatedLinks() {
        let html = "<p>x</p>" + String(repeating: "<link rel=alternate ", count: 20_000)
        #expect(Fuzz.seconds { _ = FeedDiscovery.discover(inHTML: html, baseURL: URL(string: "https://example.com/")!) } < 2)
        let longValue = "<link rel=\"alternate\" type=\"application/rss+xml\" href=\"" + String(repeating: "a", count: 200_000) + ">"
        #expect(Fuzz.seconds { _ = FeedDiscovery.discover(inHTML: longValue, baseURL: URL(string: "https://example.com/")!) } < 2)
    }
}

@Suite("Mastodon and Bluesky decoding fuzzing")
struct SocialDecodingFuzzTests {
    static let status = """
    {"id":"101","uri":"https://social.example/users/alice/statuses/101","url":"https://social.example/@alice/101",
     "created_at":"2026-12-10T09:00:00.000Z","account":{"id":"1","username":"alice","acct":"alice","display_name":"Alice","url":"https://social.example/@alice"},
     "content":"<p>Hello <a href='https://social.example/tags/swift'>#swift</a></p>","spoiler_text":"","sensitive":false,
     "visibility":"public","language":"en","reblog":null,"in_reply_to_id":null,
     "media_attachments":[{"id":"m1","type":"image","url":"https://files.social.example/m1.png","preview_url":"https://files.social.example/s.png","description":"A diagram"},
                          {"id":"m2","type":"video","url":"https://files.social.example/v.mp4","preview_url":null,"meta":{"original":{"width":640,"height":360,"duration":3.5}}}],
     "filtered":[]}
    """

    static let timeline = """
    {"cursor":"c1","feed":[{"post":{"uri":"at://did:plc:abc/app.bsky.feed.post/p1","cid":"c",
     "author":{"did":"did:plc:abc","handle":"alice.example.com","displayName":"Alice"},
     "record":{"$type":"app.bsky.feed.post","text":"Hello","createdAt":"2026-12-10T08:00:00.000Z","langs":["en"]},
     "embed":{"$type":"app.bsky.embed.images#view","images":[{"thumb":"https://cdn.bsky.app/t.jpg","fullsize":"https://cdn.bsky.app/f.jpg","alt":"x","aspectRatio":{"width":4,"height":3}}]},
     "indexedAt":"2026-12-10T08:00:01.000Z","labels":[]},
     "reason":{"$type":"app.bsky.feed.defs#reasonRepost","by":{"did":"did:plc:bob","handle":"bob.example.com"},"indexedAt":"2026-12-10T09:00:00.000Z"}},
     {"post":{"uri":"at://did:plc:abc/app.bsky.feed.post/p2","cid":"c","author":{"did":"did:plc:abc","handle":"alice.example.com"},
     "record":{"text":"Video"},"embed":{"$type":"app.bsky.embed.video#view","playlist":"https://video.bsky.app/p.m3u8","thumbnail":"https://video.bsky.app/t.jpg"},
     "indexedAt":"2026-12-10T08:00:01.000Z"}}]}
    """

    static let dictionary = [
        "null", "true", "1e999", "-1", "\"\"", "{}", "[]", "\"javascript:alert(1)\"", "\"http://127.0.0.1/x\"",
        "\"https://[::1]/v.m3u8\"", "\"file:///etc/passwd\"", "\"direct\"", "\"gifv\"", "\"audio\"", "\\u0000", "\\ud800",
        ",", ":", "\"", "{", "}", "[", "]", "\"did:plc:x/../../evil\"", "\"@evil.example\"",
    ]

    @Test("Mutated Mastodon statuses never crash and map only to safe URLs")
    func mastodon() {
        var rng = SeededGenerator(seed: 0x5051_0000)
        for round in 0..<2_000 {
            let data = Data(Fuzz.mutate(Array(Self.status.utf8), dictionary: Self.dictionary.map { Array($0.utf8) }, using: &rng))
            guard let status = try? MastodonClient.decoder().decode(MastodonStatus.self, from: data),
                  let item = MastodonMapper.item(from: status, sourceID: "s", ingestedAt: ingested)
            else { continue }
            checkSafe(item, "round \(round)")
        }
    }

    @Test("Mutated Bluesky timelines never crash and map only to safe URLs")
    func bluesky() {
        var rng = SeededGenerator(seed: 0x5051_0100)
        for round in 0..<2_000 {
            let data = Data(Fuzz.mutate(Array(Self.timeline.utf8), dictionary: Self.dictionary.map { Array($0.utf8) }, using: &rng))
            guard let page = try? JSONDecoder().decode(BlueskyTimelineResponse.self, from: data) else { continue }
            for entry in page.feed {
                guard let item = BlueskyMapper.item(from: entry, sourceID: "s", ingestedAt: ingested) else { continue }
                checkSafe(item, "round \(round)")
                if let link = item.canonicalURL { #expect(link.host == "bsky.app", "round \(round): \(link)") }
            }
        }
    }

    @Test("Deeply nested JSON is refused, not a crash")
    func deepJSON() {
        let deep = #"{"id":"#.utf8 + Array(repeating: UInt8(ascii: "["), count: 100_000)
        #expect((try? MastodonClient.decoder().decode(MastodonStatus.self, from: Data(deep))) == nil)
        #expect((try? JSONDecoder().decode(BlueskyTimelineResponse.self, from: Data(deep))) == nil)
    }
}

// Review of PR #55: an external entity in a UTF-16/UTF-32 document is not reported to the parser delegate, so the
// byte check must catch every multi-byte form; and OPML prefers the spec's exact attribute spelling.
@Suite("XML safety and OPML attribute spelling")
struct XMLSafetyEncodingTests {
    private let doc = #"<?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/hosts">]><r>&x;</r>"#

    @Test(arguments: [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian])
    func entityDeclarationsAreSeenInEveryEncoding(encoding: String.Encoding) throws {
        let data = try #require(doc.data(using: encoding))
        #expect(XMLSafety.declaresEntities(data))
    }

    @Test func plainFeedsAreNotFlagged() {
        #expect(!XMLSafety.declaresEntities(Data(#"<?xml version="1.0"?><rss><channel><title>T</title></channel></rss>"#.utf8)))
    }

    @Test func opmlPrefersTheExactXmlUrlSpelling() throws {
        let opml = #"<opml version="2.0"><body><outline text="A" XMLURL="https://c.example/feed" xmlurl="https://b.example/feed" xmlUrl="https://a.example/feed"/></body></opml>"#
        let result = try OPMLCodec.parse(data: Data(opml.utf8))
        #expect(result.entries.map(\.feedURL.absoluteString) == ["https://a.example/feed"])
    }
}
