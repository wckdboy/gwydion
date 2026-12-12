import Foundation
import Testing
@testable import GwydionConnectors
import GwydionCore

// Issue #16: image attachments from every supported source, with tracking pixels dropped.
// Synthetic fixtures only.

private func images(_ item: FeedItem) -> [String] {
    item.imageAttachments.map(\.mediaURL.absoluteString)
}

private func rssItem(_ body: String, namespaces: String = "") -> String {
    """
    <?xml version="1.0"?>
    <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:content="http://purl.org/rss/1.0/modules/content/" \(namespaces)>
    <channel><title>Images</title><link>https://img.example.com/</link>
    <itunes:image href="https://img.example.com/show-art.jpg"/>
    <item><guid>i1</guid><title>Item</title><link>https://img.example.com/posts/1</link>
    \(body)
    </item></channel></rss>
    """
}

@Suite("Feed image capture")
struct FeedImageCaptureTests {
    @Test("media:content images keep alt text from media:description and declared size")
    func mediaContent() throws {
        let item = try #require(try parse(rssItem("""
        <media:content url="https://img.example.com/a.jpg" medium="image" width="1200" height="800">
          <media:title>Title text</media:title>
          <media:description>A harbour at dawn</media:description>
        </media:content>
        <description>Body</description>
        """)).items.first)
        let image = try #require(item.primaryImage)
        #expect(image.mediaURL.absoluteString == "https://img.example.com/a.jpg")
        #expect(image.altText == "A harbour at dawn")
        #expect(image.width == 1200 && image.height == 800)
        #expect(item.summary == "Body", "media:description must not become the item summary")
        #expect(item.title == "Item", "media:title must not become the item title")
    }

    @Test("media:thumbnail becomes the preview of the first declared image")
    func thumbnailAsPreview() throws {
        let item = try #require(try parse(rssItem("""
        <media:thumbnail url="https://img.example.com/a-small.jpg" width="300" height="200"/>
        <media:content url="https://img.example.com/a.jpg" type="image/jpeg"/>
        """)).items.first)
        #expect(images(item) == ["https://img.example.com/a.jpg"])
        #expect(item.primaryImage?.previewURL?.absoluteString == "https://img.example.com/a-small.jpg")
    }

    @Test("Without a declared image, thumbnails are the images (video feeds)")
    func thumbnailsAlone() throws {
        let item = try #require(try parse(rssItem("""
        <media:group>
          <media:title>Clip</media:title>
          <media:content url="https://video.example.com/v/1" type="application/x-shockwave-flash" width="640" height="390"/>
          <media:thumbnail url="https://img.example.com/v1.jpg" width="480" height="360"/>
          <media:description>A talk about rivers</media:description>
        </media:group>
        """)).items.first)
        #expect(images(item) == ["https://img.example.com/v1.jpg"])
        #expect(item.primaryImage?.width == 480)
    }

    @Test("A media:group yields one image (its first rendition), with the group's description as alt")
    func mediaGroup() throws {
        let item = try #require(try parse(rssItem("""
        <media:group>
          <media:content url="https://img.example.com/big.jpg" medium="image" width="2000" height="1000"/>
          <media:content url="https://img.example.com/medium.jpg" medium="image" width="1000" height="500"/>
          <media:description>Two renditions</media:description>
        </media:group>
        """)).items.first)
        #expect(images(item) == ["https://img.example.com/big.jpg"])
        #expect(item.primaryImage?.altText == "Two renditions")
    }

    @Test("RSS image enclosures, typed or by extension, and item-level itunes:image; channel art is ignored")
    func enclosuresAndITunes() throws {
        let item = try #require(try parse(rssItem("""
        <enclosure url="https://img.example.com/cover.png" type="image/png" length="1"/>
        <enclosure url="https://img.example.com/untyped.webp"/>
        <enclosure url="https://cdn.example.com/ep.mp3" type="audio/mpeg" length="1"/>
        <itunes:image href="https://img.example.com/episode-art.jpg"/>
        """)).items.first)
        #expect(images(item) == [
            "https://img.example.com/cover.png",
            "https://img.example.com/untyped.webp",
            "https://img.example.com/episode-art.jpg",
        ])
        #expect(item.attachments.contains { $0.kind == .audio })
        #expect(!images(item).contains("https://img.example.com/show-art.jpg"))
    }

    @Test("Inline <img> in content:encoded is captured after declared media, resolved against the item link")
    func inlineImages() throws {
        let item = try #require(try parse(rssItem("""
        <media:content url="https://img.example.com/lead.jpg" medium="image"/>
        <content:encoded><![CDATA[
          <p>Text</p>
          <img src="/uploads/inline.jpg" alt="Inline photo" width="800" height="600">
          <img srcset="https://img.example.com/s-1x.jpg 1x, https://img.example.com/s-2x.jpg 2x">
          <img src="https://img.example.com/lead.jpg">
        ]]></content:encoded>
        """)).items.first)
        #expect(images(item) == [
            "https://img.example.com/lead.jpg",
            "https://img.example.com/uploads/inline.jpg",
            "https://img.example.com/s-1x.jpg",
        ])
        #expect(item.imageAttachments[1].altText == "Inline photo")
        #expect(item.imageAttachments[1].width == 800)
        #expect(Set(item.attachments.map(\.id)).count == item.attachments.count, "attachment IDs are unique")
    }

    @Test("Atom image enclosures are captured with their title as alt text")
    func atomEnclosure() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>A</title>
        <entry><id>e1</id><title>E</title><updated>2026-12-10T10:00:00Z</updated>
        <link rel="alternate" href="https://atom.example.com/e1"/>
        <link rel="enclosure" type="image/jpeg" href="https://atom.example.com/e1.jpg" title="Cover art"/>
        <content type="html">&lt;p&gt;Hi &lt;img src="https://atom.example.com/inline.png" alt="x"&gt;&lt;/p&gt;</content>
        </entry></feed>
        """
        let item = try #require(try parse(xml).items.first)
        #expect(images(item) == ["https://atom.example.com/e1.jpg", "https://atom.example.com/inline.png"])
        #expect(item.primaryImage?.altText == "Cover art")
    }

    @Test("JSON Feed image and banner_image come first, then attachments' images, then inline images")
    func jsonFeed() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"J","items":[
          {"id":"1","url":"https://json.example.com/1","content_html":"<p>x <img src=\\"https://json.example.com/inline.jpg\\"></p>",
           "image":"https://json.example.com/main.jpg","banner_image":"/banner.jpg",
           "attachments":[{"url":"https://json.example.com/att.png","mime_type":"image/png","title":"Attached"}]}
        ]}
        """
        let item = try #require(try parse(json, feedURL: "https://json.example.com/feed.json").items.first)
        #expect(images(item) == [
            "https://json.example.com/att.png",
            "https://json.example.com/main.jpg",
            "https://json.example.com/banner.jpg",
            "https://json.example.com/inline.jpg",
        ])
        #expect(item.primaryImage?.altText == "Attached")
    }

    @Test("Tracking pixels, http and data images never become attachments", arguments: [
        #"<img src="https://feeds.feedburner.com/~r/example/~4/abc" height="1" width="1">"#,
        #"<img src="https://feeds.feedburner.com/~ff/example?d=1">"#,
        #"<img src="https://pixel.wp.com/b.gif?host=x">"#,
        #"<img src="https://stats.wordpress.com/g.gif?blog=1">"#,
        #"<img src="https://x.us1.list-manage.com/track/open.php?u=1">"#,
        #"<img src="https://ad.doubleclick.net/activity;src=1">"#,
        #"<img src="https://img.example.com/pixel?id=1">"#,
        #"<img src="https://img.example.com/1x1.gif">"#,
        #"<img src="https://img.example.com/e/open.gif">"#,
        #"<img src="https://img.example.com/real.jpg" width="1" height="1">"#,
        #"<img src="https://img.example.com/real.jpg" width="3">"#,
        #"<img src="http://img.example.com/insecure.jpg">"#,
        #"<img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=">"#,
    ])
    func dropsPixels(_ tag: String) throws {
        let item = try #require(try parse(rssItem("<content:encoded><![CDATA[<p>Body</p>\(tag)]]></content:encoded>")).items.first)
        #expect(item.imageAttachments.isEmpty, "\(tag)")
    }

    @Test("Declared media follow the same pixel rules")
    func declaredPixels() throws {
        let item = try #require(try parse(rssItem("""
        <media:content url="https://img.example.com/a.jpg" medium="image" width="1" height="1"/>
        <media:content url="http://img.example.com/b.jpg" medium="image"/>
        <enclosure url="https://pixel.wp.com/c.gif" type="image/gif"/>
        <media:thumbnail url="https://stats.wordpress.com/t.gif"/>
        """)).items.first)
        #expect(item.imageAttachments.isEmpty)
    }

    @Test("At most maxImagesPerItem images are kept per item")
    func capped() throws {
        let tags = (0..<40).map { "<media:content url=\"https://img.example.com/\($0).jpg\" medium=\"image\"/>" }.joined()
        let item = try #require(try parse(rssItem(tags)).items.first)
        #expect(item.imageAttachments.count == SyndicationParser.maxImagesPerItem)
    }
}

@Suite("Social image mapping")
struct SocialImageMappingTests {
    @Test("Mastodon images carry alt text, preview_url and meta.original dimensions")
    func mastodon() throws {
        let json = """
        {"id":"1","uri":"https://social.example/users/a/statuses/1","url":"https://social.example/@a/1",
         "created_at":"2026-12-10T09:00:00.000Z","account":{"id":"1","username":"a","acct":"a","display_name":"A","url":null},
         "content":"<p>Hi</p>","spoiler_text":"","sensitive":false,"visibility":"public","language":"en","reblog":null,
         "media_attachments":[
           {"id":"m1","type":"image","url":"https://files.social.example/m1.png","preview_url":"https://files.social.example/small/m1.png",
            "description":"  A diagram  ","meta":{"original":{"width":1920,"height":1080,"size":"1920x1080","aspect":1.7777},"small":{"width":400,"height":225}}},
           {"id":"m2","type":"gifv","url":"https://files.social.example/m2.mp4","preview_url":"https://files.social.example/small/m2.png",
            "description":null,"meta":{"focus":{"x":0,"y":0},"original":{"width":"not a number"}}}
         ],"filtered":[]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(MastodonStatus.self, from: Data(json.utf8))
        let item = try #require(MastodonMapper.item(from: status, sourceID: "s", ingestedAt: .now))
        let image = try #require(item.primaryImage)
        #expect(image.altText == "A diagram")
        #expect(image.previewURL?.absoluteString == "https://files.social.example/small/m1.png")
        #expect(image.width == 1920 && image.height == 1080)
        let gif = try #require(item.attachments.last)
        #expect(gif.kind == .video && gif.previewURL != nil && gif.width == nil, "malformed meta is ignored, not fatal")
    }

    @Test("Bluesky images carry alt, thumb and aspect ratio, including recordWithMedia embeds")
    func bluesky() throws {
        let author = #"{"did":"did:plc:alice","handle":"alice.example.com","displayName":"Alice"}"#
        func post(_ id: String, embed: String) -> String {
            """
            {"post":{"uri":"at://did:plc:alice/app.bsky.feed.post/\(id)","author":\(author),
             "record":{"text":"Look","createdAt":"2026-12-10T09:00:00.000Z"},"indexedAt":"2026-12-10T09:00:00.000Z",
             "embed":\(embed)}}
            """
        }
        let images = #"""
        {"$type":"app.bsky.embed.images#view","images":[
          {"thumb":"https://cdn.bsky.example/thumb/1.jpg","fullsize":"https://cdn.bsky.example/full/1.jpg","alt":"A cat","aspectRatio":{"width":4,"height":3}}]}
        """#
        let withRecord = #"""
        {"$type":"app.bsky.embed.recordWithMedia#view","record":{},"media":{"$type":"app.bsky.embed.images#view","images":[
          {"thumb":"https://cdn.bsky.example/thumb/2.jpg","fullsize":"https://cdn.bsky.example/full/2.jpg","alt":""}]}}
        """#
        let json = #"{"feed":["# + post("p1", embed: images) + "," + post("p2", embed: withRecord) + "]}"
        let page = try JSONDecoder().decode(BlueskyTimelineResponse.self, from: Data(json.utf8))
        let items = page.feed.compactMap { BlueskyMapper.item(from: $0, sourceID: "s", ingestedAt: .now) }
        #expect(items.count == 2)
        let first = try #require(items[0].primaryImage)
        #expect(first.altText == "A cat")
        #expect(first.previewURL?.absoluteString == "https://cdn.bsky.example/thumb/1.jpg")
        #expect(first.aspectRatio == 4.0 / 3.0)
        let second = try #require(items[1].primaryImage)
        #expect(second.mediaURL.absoluteString == "https://cdn.bsky.example/full/2.jpg")
        #expect(second.altText == nil, "empty alt is no alt")
    }
}
