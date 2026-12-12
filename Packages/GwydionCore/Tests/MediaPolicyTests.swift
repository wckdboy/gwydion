import Foundation
import Testing
@testable import GwydionCore

// Issue #44: which media may stream, and what a tap on a video does under each setting and network.

@Suite("Media playback policy")
struct MediaPlaybackPolicyTests {
    private let clip = URL(string: "https://cdn.video.example.com/clip.mp4")!
    private let wifi = NetworkPathConditions.unconstrained
    private let cellular = NetworkPathConditions(isExpensive: true)
    private let lowData = NetworkPathConditions(isExpensive: false, isConstrained: true)
    private let lowDataCellular = NetworkPathConditions(isExpensive: true, isConstrained: true)

    @Test("Only https references on public hosts are playable", arguments: [
        ("https://cdn.video.example.com/clip.mp4", true),
        ("https://video.bsky.example/watch/x/playlist.m3u8", true),
        ("http://cdn.video.example.com/clip.mp4", false),
        ("file:///tmp/clip.mp4", false),
        ("data:video/mp4;base64,AAAA", false),
        ("https://user:pw@cdn.video.example.com/clip.mp4", false),
        ("https://localhost/clip.mp4", false),
        ("https://192.168.1.4/clip.mp4", false),
        ("https://[::1]/clip.mp4", false),
        ("https://demo.gwydion.invalid/clip.mp4", false),
    ])
    func playableURLs(raw: String, playable: Bool) {
        #expect((MediaReferencePolicy.playableURL(URL(string: raw)) != nil) == playable, "\(raw)")
    }

    @Test("WebM and Ogg are not likely playable; undeclared MP4 and HLS are")
    func likelyPlayable() {
        #expect(!MediaReferencePolicy.isLikelyPlayable(mimeType: "video/webm", url: nil))
        #expect(!MediaReferencePolicy.isLikelyPlayable(mimeType: nil, url: URL(string: "https://x.example/a.webm")))
        #expect(MediaReferencePolicy.isLikelyPlayable(mimeType: "video/mp4", url: nil))
        #expect(MediaReferencePolicy.isLikelyPlayable(mimeType: nil, url: URL(string: "https://x.example/a.m3u8")))
    }

    @Test("Wi-Fi only (the default) streams on Wi-Fi and holds back on cellular and in Low Data Mode")
    func wifiOnly() {
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .wifiOnly, path: wifi)
            == .play(allowsExpensiveNetworkAccess: false, allowsConstrainedNetworkAccess: false))
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .wifiOnly, path: cellular) == .blocked(.cellular))
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .wifiOnly, path: lowData) == .blocked(.lowDataMode))
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .wifiOnly, path: lowDataCellular) == .blocked(.lowDataMode),
                "Low Data Mode is the more specific reason")
    }

    @Test("Always streams on cellular but still respects Low Data Mode")
    func always() {
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .always, path: cellular)
            == .play(allowsExpensiveNetworkAccess: true, allowsConstrainedNetworkAccess: false))
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .always, path: lowData) == .blocked(.lowDataMode))
    }

    @Test("Off, or Load images off, never streams without asking")
    func blocked() {
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: true, setting: .off, path: wifi) == .blocked(.playbackOff))
        #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: false, setting: .always, path: wifi) == .blocked(.mediaOff))
    }

    @Test("Play anyway streams on any network, but never an unsafe reference")
    func override() {
        for path in [wifi, cellular, lowData, lowDataCellular] {
            #expect(MediaPlaybackPolicy.decide(url: clip, loadImages: false, setting: .off, path: path, userOverride: true)
                == .play(allowsExpensiveNetworkAccess: true, allowsConstrainedNetworkAccess: true))
        }
        let insecure = URL(string: "http://cdn.video.example.com/clip.mp4")!
        #expect(MediaPlaybackPolicy.decide(url: insecure, loadImages: true, setting: .always, path: wifi, userOverride: true) == .unavailable)
    }

    @Test("Durations parse from seconds and clock time", arguments: [
        ("88", 88.0), ("88.65", 88.65), ("1:28", 88.0), ("0:01:28.65", 88.65), ("1:02:03", 3723.0),
    ])
    func durations(raw: String, seconds: Double) {
        #expect(abs((MediaDurationParser.seconds(raw) ?? -1) - seconds) < 0.0001)
    }

    @Test("Malformed durations are ignored", arguments: ["", "abc", "1:2:3:4", "-5", "0", "1:75", "1.5:00"])
    func badDurations(raw: String) {
        #expect(MediaDurationParser.seconds(raw) == nil)
    }

    @Test("Video posters load as images with the video's alt text; non-positive durations are dropped")
    func posterImage() {
        let video = Attachment(id: "v", itemID: "i", mediaURL: clip, kind: .video, altText: "Waves",
                               previewURL: URL(string: "https://cdn.video.example.com/p.jpg"), durationSeconds: -1)
        #expect(video.posterImage?.kind == .image)
        #expect(video.posterImage?.mediaURL.absoluteString == "https://cdn.video.example.com/p.jpg")
        #expect(video.posterImage?.altText == "Waves")
        #expect(video.durationSeconds == nil)
        let image = Attachment(id: "a", itemID: "i", mediaURL: URL(string: "https://img.example.com/a.jpg")!, kind: .image)
        #expect(image.posterImage == nil)
    }
}
