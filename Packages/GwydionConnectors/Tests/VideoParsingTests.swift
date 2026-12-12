import Foundation
import Testing
@testable import GwydionConnectors
import GwydionCore

// Issue #44: video (and audio) attachments from every supported source, with poster, MIME type, size and
// duration where the format declares them. Synthetic fixtures only.

private func rssItem(_ body: String) -> String {
    """
    <?xml version="1.0"?>
    <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
    <channel><title>Video</title><link>https://video.example.com/</link>
    <item><guid>v1</guid><title>Clip</title><link>https://video.example.com/posts/1</link>
    \(body)
    </item></channel></rss>
    """
}

@Suite("Feed video capture")
struct FeedVideoCaptureTests {
    @Test("RSS video enclosure with an item-level media:thumbnail and itunes:duration")
    func rssEnclosure() throws {
        let item = try #require(try parse(rssItem("""
        <enclosure url="https://cdn.video.example.com/clip.mp4" type="video/mp4" length="1048576"/>
        <media:thumbnail url="https://cdn.video.example.com/poster.jpg" width="1280" height="720"/>
        <itunes:duration>1:02:03</itunes:duration>
        """)).items.first)
        let video = try #require(item.videoAttachments.first)
        #expect(video.mediaURL.absoluteString == "https://cdn.video.example.com/clip.mp4")
        #expect(video.mimeType == "video/mp4")
        #expect(video.previewURL?.absoluteString == "https://cdn.video.example.com/poster.jpg")
        #expect(video.durationSeconds == 3_723)
        #expect(item.imageAttachments.isEmpty, "the thumbnail is the video's poster, not a separate image")
        #expect(item.leadVisual == video)
        #expect(video.posterImage?.kind == .image)
    }

    @Test("media:content video keeps its nested thumbnail, size, duration and description")
    func mediaContent() throws {
        let item = try #require(try parse(rssItem("""
        <media:content url="https://cdn.video.example.com/talk.m4v" type="video/x-m4v" medium="video" width="1920" height="1080" duration="95">
          <media:thumbnail url="https://cdn.video.example.com/talk.jpg"/>
          <media:description>A talk about rivers</media:description>
        </media:content>
        """)).items.first)
        let video = try #require(item.videoAttachments.first)
        #expect(video.width == 1920 && video.height == 1080)
        #expect(video.durationSeconds == 95)
        #expect(video.altText == "A talk about rivers")
        #expect(video.previewURL?.absoluteString == "https://cdn.video.example.com/talk.jpg")
        #expect(item.imageAttachments.isEmpty)
    }

    @Test("A media:group yields one video, preferring a rendition AVFoundation plays, with the group thumbnail as poster")
    func mediaGroup() throws {
        let item = try #require(try parse(rssItem("""
        <media:group>
          <media:content url="https://cdn.video.example.com/clip.webm" type="video/webm" width="1280" height="720" duration="30"/>
          <media:content url="https://cdn.video.example.com/clip-720.mp4" type="video/mp4" width="1280" height="720" duration="30"/>
          <media:content url="https://cdn.video.example.com/clip-480.mp4" type="video/mp4" width="854" height="480" duration="30"/>
          <media:thumbnail url="https://cdn.video.example.com/clip.jpg" width="1280" height="720"/>
          <media:description>Three renditions</media:description>
        </media:group>
        """)).items.first)
        #expect(item.videoAttachments.map(\.mediaURL.absoluteString) == ["https://cdn.video.example.com/clip-720.mp4"])
        let video = try #require(item.videoAttachments.first)
        #expect(video.previewURL?.absoluteString == "https://cdn.video.example.com/clip.jpg")
        #expect(video.altText == "Three renditions")
        #expect(video.durationSeconds == 30)
        #expect(item.imageAttachments.isEmpty)
    }

    @Test("Atom link rel=enclosure with a video type")
    func atomEnclosure() throws {
        let feed = try parse("""
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom"><title>V</title><id>urn:v</id><updated>2026-12-10T00:00:00Z</updated>
        <entry><id>urn:v:1</id><title>Clip</title><updated>2026-12-10T00:00:00Z</updated>
          <link rel="alternate" href="https://video.example.com/1"/>
          <link rel="enclosure" type="video/quicktime" href="https://cdn.video.example.com/clip.mov" length="2048" title="Harbour timelapse"/>
        </entry></feed>
        """)
        let video = try #require(feed.items.first?.videoAttachments.first)
        #expect(video.mediaURL.absoluteString == "https://cdn.video.example.com/clip.mov")
        #expect(video.mimeType == "video/quicktime")
        #expect(video.altText == "Harbour timelapse")
        #expect(video.previewURL == nil && video.posterImage == nil)
    }

    @Test("JSON Feed video attachment takes duration_in_seconds, and the item image becomes its poster")
    func jsonFeed() throws {
        let feed = try parse("""
        {"version":"https://jsonfeed.org/version/1.1","title":"V","items":[
          {"id":"1","url":"https://video.example.com/1","title":"Clip","content_text":"Watch",
           "image":"https://cdn.video.example.com/poster.jpg",
           "attachments":[{"url":"https://cdn.video.example.com/clip.mp4","mime_type":"video/mp4","title":"Clip","duration_in_seconds":42.5}]}
        ]}
        """, feedURL: "https://video.example.com/feed.json")
        let item = try #require(feed.items.first)
        let video = try #require(item.videoAttachments.first)
        #expect(video.durationSeconds == 42.5)
        #expect(video.mimeType == "video/mp4")
        #expect(video.previewURL?.absoluteString == "https://cdn.video.example.com/poster.jpg")
        #expect(item.imageAttachments.isEmpty)
    }

    @Test("Video over http or on a private host is never stored as playable media")
    func insecureVideoIsALink() throws {
        let item = try #require(try parse(rssItem("""
        <enclosure url="http://cdn.video.example.com/clip.mp4" type="video/mp4"/>
        <enclosure url="https://192.168.1.10/clip.mp4" type="video/mp4"/>
        """)).items.first)
        #expect(item.videoAttachments.isEmpty)
        #expect(item.attachments.map(\.kind) == [.link, .link])
    }

    @Test("Podcast audio enclosures keep MIME type and itunes:duration")
    func audioEnclosure() throws {
        let item = try #require(try parse(rssItem("""
        <enclosure url="https://cdn.audio.example.com/ep1.mp3" type="audio/mpeg" length="1"/>
        <itunes:duration>3605</itunes:duration>
        """)).items.first)
        let audio = try #require(item.audioAttachments.first)
        #expect(audio.mimeType == "audio/mpeg")
        #expect(audio.durationSeconds == 3_605)
        #expect(item.leadVisual == nil)
    }

    @Test("A YouTube-style group (Flash link plus thumbnail) still yields the thumbnail as an image")
    func flashGroupIsUnchanged() throws {
        let item = try #require(try parse(rssItem("""
        <media:group>
          <media:content url="https://video.example.com/v/1" type="application/x-shockwave-flash"/>
          <media:thumbnail url="https://img.example.com/v1.jpg" width="480" height="360"/>
        </media:group>
        """)).items.first)
        #expect(item.videoAttachments.isEmpty)
        #expect(item.imageAttachments.map(\.mediaURL.absoluteString) == ["https://img.example.com/v1.jpg"])
    }
}

@Suite("Social video mapping")
struct SocialVideoMappingTests {
    @Test("Mastodon video and gifv carry preview_url as poster, dimensions and meta duration")
    func mastodon() throws {
        let json = """
        {"id":"1","uri":"https://social.example/users/a/statuses/1","url":"https://social.example/@a/1",
         "created_at":"2026-12-10T09:00:00.000Z","account":{"id":"1","username":"a","acct":"a","display_name":"A","url":null},
         "content":"<p>Hi</p>","spoiler_text":"","sensitive":false,"visibility":"public","language":"en","reblog":null,
         "media_attachments":[
           {"id":"m1","type":"video","url":"https://files.social.example/m1.mp4","preview_url":"https://files.social.example/small/m1.png",
            "description":"Waves","meta":{"length":"0:01:28.65","duration":88.65,"fps":24,"size":"1280x720","width":1280,"height":720,
            "original":{"width":1280,"height":720,"frame_rate":"6159375/249269","duration":88.654,"bitrate":862056},
            "small":{"width":400,"height":225,"size":"400x225","aspect":1.7777}}},
           {"id":"m2","type":"gifv","url":"https://files.social.example/m2.mp4","preview_url":"https://files.social.example/small/m2.png",
            "description":null,"meta":{"duration":1.11,"original":{"width":600,"height":332,"frame_rate":"100/3","bitrate":1627639}}},
           {"id":"m3","type":"video","url":"http://files.social.example/m3.mp4","preview_url":null,"description":null}
         ],"filtered":[]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(MastodonStatus.self, from: Data(json.utf8))
        let item = try #require(MastodonMapper.item(from: status, sourceID: "s", ingestedAt: .now))
        #expect(item.videoAttachments.count == 2, "the http video is kept as a link only")
        let video = item.videoAttachments[0]
        #expect(video.durationSeconds == 88.654)
        #expect(video.width == 1280 && video.height == 720)
        #expect(video.previewURL?.absoluteString == "https://files.social.example/small/m1.png")
        #expect(video.altText == "Waves")
        let gif = item.videoAttachments[1]
        #expect(gif.durationSeconds == 1.11, "falls back to the top-level meta.duration")
        #expect(item.attachments.last?.kind == .link)
    }

    @Test("Bluesky video embeds map the HLS playlist, thumbnail, alt and aspect ratio, including recordWithMedia")
    func bluesky() throws {
        let author = #"{"did":"did:plc:alice","handle":"alice.example.com","displayName":"Alice"}"#
        func post(_ id: String, embed: String) -> String {
            """
            {"post":{"uri":"at://did:plc:alice/app.bsky.feed.post/\(id)","author":\(author),
             "record":{"text":"Look","createdAt":"2026-12-10T09:00:00.000Z"},"indexedAt":"2026-12-10T09:00:00.000Z",
             "embed":\(embed)}}
            """
        }
        let video = #"""
        {"$type":"app.bsky.embed.video#view","cid":"bafyvideo","playlist":"https://video.bsky.example/watch/did/bafyvideo/playlist.m3u8",
         "thumbnail":"https://video.bsky.example/watch/did/bafyvideo/thumbnail.jpg","alt":"A boat","aspectRatio":{"width":9,"height":16}}
        """#
        let withRecord = #"""
        {"$type":"app.bsky.embed.recordWithMedia#view","record":{},"media":{"$type":"app.bsky.embed.video#view","cid":"bafy2",
         "playlist":"https://video.bsky.example/watch/did/bafy2/playlist.m3u8"}}
        """#
        let insecure = #"""
        {"$type":"app.bsky.embed.video#view","cid":"bafy3","playlist":"http://video.bsky.example/watch/did/bafy3/playlist.m3u8"}
        """#
        let json = #"{"feed":["# + [post("p1", embed: video), post("p2", embed: withRecord), post("p3", embed: insecure)].joined(separator: ",") + "]}"
        let page = try JSONDecoder().decode(BlueskyTimelineResponse.self, from: Data(json.utf8))
        let items = page.feed.compactMap { BlueskyMapper.item(from: $0, sourceID: "s", ingestedAt: .now) }
        #expect(items.count == 3)
        let first = try #require(items[0].videoAttachments.first)
        #expect(first.mediaURL.absoluteString == "https://video.bsky.example/watch/did/bafyvideo/playlist.m3u8")
        #expect(first.previewURL?.absoluteString == "https://video.bsky.example/watch/did/bafyvideo/thumbnail.jpg")
        #expect(first.altText == "A boat")
        #expect(first.aspectRatio == 9.0 / 16.0)
        #expect(first.durationSeconds == nil && first.mimeType == nil, "the lexicon declares neither")
        #expect(items[0].hasRemoteMedia)
        let second = try #require(items[1].videoAttachments.first)
        #expect(second.previewURL == nil)
        #expect(items[2].attachments.isEmpty, "an http playlist is never streamed")
    }
}

// Review of PR #46: absurd declared durations are dropped (formatting `1e20` seconds trapped), and a JSON Feed that
// declares `duration_in_seconds` as a string still parses.
@Suite("Declared media durations")
struct DeclaredDurationTests {
    @Test("1e20 seconds is dropped from media:content duration and itunes:duration")
    func hugeRSSDurations() throws {
        let media = try #require(try parse(rssItem("""
        <media:content url="https://cdn.video.example.com/a.mp4" type="video/mp4" medium="video" duration="1e20"/>
        """)).items.first)
        #expect(media.videoAttachments.first?.durationSeconds == nil)
        let itunes = try #require(try parse(rssItem("""
        <enclosure url="https://cdn.audio.example.com/ep.mp3" type="audio/mpeg" length="1"/>
        <itunes:duration>1e20</itunes:duration>
        """)).items.first)
        #expect(itunes.audioAttachments.first != nil)
        #expect(itunes.audioAttachments.first?.durationSeconds == nil)
        let tooLong = try #require(try parse(rssItem("""
        <enclosure url="https://cdn.audio.example.com/ep.mp3" type="audio/mpeg" length="1"/>
        <itunes:duration>200:00:00</itunes:duration>
        """)).items.first)
        #expect(tooLong.audioAttachments.first?.durationSeconds == nil, "more than seven days")
    }

    @Test("JSON Feed duration_in_seconds: 1e20 is dropped, a string is parsed, a bad value loses only the duration")
    func jsonFeedDurations() throws {
        func feed(_ duration: String) throws -> FeedItem? {
            try parse("""
            {"version":"https://jsonfeed.org/version/1.1","title":"V","items":[
              {"id":"1","url":"https://video.example.com/1","title":"Clip",
               "attachments":[{"url":"https://cdn.video.example.com/clip.mp4","mime_type":"video/mp4","duration_in_seconds":\(duration)}]}
            ]}
            """, feedURL: "https://video.example.com/feed.json").items.first
        }
        #expect(try feed("1e20")?.videoAttachments.first?.durationSeconds == nil)
        #expect(try feed(#""88""#)?.videoAttachments.first?.durationSeconds == 88, "a string no longer fails the whole feed")
        #expect(try feed(#""1:28""#)?.videoAttachments.first?.durationSeconds == 88)
        #expect(try feed(#""1e20""#)?.videoAttachments.first?.durationSeconds == nil)
        let odd = try #require(try feed(#"{"seconds":1}"#))
        #expect(odd.videoAttachments.count == 1)
        #expect(odd.videoAttachments.first?.durationSeconds == nil)
    }

    @Test("Mastodon meta duration 1e20 is dropped")
    func hugeMastodonDuration() throws {
        let json = """
        {"id":"1","uri":"https://social.example/users/a/statuses/1","url":"https://social.example/@a/1",
         "created_at":"2026-12-10T09:00:00.000Z","account":{"id":"1","username":"a","acct":"a","display_name":"A","url":null},
         "content":"<p>Hi</p>","spoiler_text":"","sensitive":false,"visibility":"public","language":"en","reblog":null,
         "media_attachments":[
           {"id":"m1","type":"video","url":"https://files.social.example/m1.mp4","preview_url":null,"description":null,
            "meta":{"duration":1e20,"original":{"width":1280,"height":720,"duration":1e20}}}
         ],"filtered":[]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(MastodonStatus.self, from: Data(json.utf8))
        let item = try #require(MastodonMapper.item(from: status, sourceID: "s", ingestedAt: .now))
        let video = try #require(item.videoAttachments.first)
        #expect(video.durationSeconds == nil)
    }
}

@Suite("GIF-style video")
struct LoopingVideoTests {
    @Test("Mastodon gifv loops; video does not")
    func mastodonGifv() throws {
        let json = """
        {"id":"1","uri":"https://social.example/users/a/statuses/1","url":"https://social.example/@a/1",
         "created_at":"2026-12-10T09:00:00.000Z","account":{"id":"1","username":"a","acct":"a","display_name":"A","url":null},
         "content":"<p>Hi</p>","spoiler_text":"","sensitive":false,"visibility":"public","language":"en","reblog":null,
         "media_attachments":[
           {"id":"m1","type":"video","url":"https://files.social.example/m1.mp4","preview_url":null,"description":null},
           {"id":"m2","type":"gifv","url":"https://files.social.example/m2.mp4","preview_url":null,"description":null}
         ],"filtered":[]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(MastodonStatus.self, from: Data(json.utf8))
        let item = try #require(MastodonMapper.item(from: status, sourceID: "s", ingestedAt: .now))
        #expect(item.videoAttachments.map(\.loops) == [false, true])
    }

    @Test("Bluesky video with presentation gif loops, also inside recordWithMedia")
    func blueskyGif() throws {
        let author = #"{"did":"did:plc:alice","handle":"alice.example.com","displayName":"Alice"}"#
        func post(_ id: String, embed: String) -> String {
            """
            {"post":{"uri":"at://did:plc:alice/app.bsky.feed.post/\(id)","author":\(author),
             "record":{"text":"Look","createdAt":"2026-12-10T09:00:00.000Z"},"indexedAt":"2026-12-10T09:00:00.000Z",
             "embed":\(embed)}}
            """
        }
        let gif = #"""
        {"$type":"app.bsky.embed.video#view","cid":"g","playlist":"https://video.bsky.example/watch/did/g/playlist.m3u8","presentation":"gif"}
        """#
        let plain = #"""
        {"$type":"app.bsky.embed.video#view","cid":"v","playlist":"https://video.bsky.example/watch/did/v/playlist.m3u8","presentation":"default"}
        """#
        let nested = #"""
        {"$type":"app.bsky.embed.recordWithMedia#view","record":{},"media":{"$type":"app.bsky.embed.video#view","cid":"n",
         "playlist":"https://video.bsky.example/watch/did/n/playlist.m3u8","presentation":"gif"}}
        """#
        let json = #"{"feed":["# + [post("p1", embed: gif), post("p2", embed: plain), post("p3", embed: nested)].joined(separator: ",") + "]}"
        let page = try JSONDecoder().decode(BlueskyTimelineResponse.self, from: Data(json.utf8))
        let items = page.feed.compactMap { BlueskyMapper.item(from: $0, sourceID: "s", ingestedAt: .now) }
        #expect(items.map { $0.videoAttachments.first?.loops } == [true, false, true])
    }
}
