import Foundation
import Synchronization
import Testing
@testable import GwydionNetworking
import GwydionCore

// Review of PR #46: the video path runs the DNS check, revalidates redirects through the strict client, and checks
// every URI of an HLS playlist before AVPlayer sees the stream. Stub transport and resolver only.

private struct PreflightResolver: HostResolver {
    func resolve(_ host: String) async throws -> [IPAddress] {
        switch host {
        case "rebind.example": return [.v4(10 << 24 | 5)]
        case "unknown.example": throw GwydionError.offline
        default: return [.v4(93 << 24 | 184 << 16 | 216 << 8 | 34)]
        }
    }
}

/// Answers by URL; a `redirect` entry stands for a redirect the strict client followed (its final URL).
private final class StubHTTP: HTTPClient, @unchecked Sendable {
    struct Answer { var status = 200; var headers: [String: String] = [:]; var body = ""; var finalURL: String? = nil }
    private let answers: [String: Answer]
    private let log = Mutex<[HTTPRequest]>([])

    init(_ answers: [String: Answer]) { self.answers = answers }

    var requests: [HTTPRequest] { log.withLock { $0 } }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        log.withLock { $0.append(request) }
        guard let answer = answers[request.url.absoluteString] else { throw GwydionError.offline }
        return HTTPResponse(
            statusCode: answer.status,
            headers: answer.headers,
            body: Data(answer.body.utf8),
            finalURL: URL(string: answer.finalURL ?? request.url.absoluteString)!
        )
    }
}

private func preflight(_ answers: [String: StubHTTP.Answer]) -> (MediaPreflight, StubHTTP) {
    let http = StubHTTP(answers)
    return (MediaPreflight(http: http, resolver: PreflightResolver()), http)
}

private let refusesBlocked: @Sendable (URL) -> String? = { url in
    url.host?.hasSuffix("blocked.example") == true ? "Switched off" : nil
}

@Suite("Media preflight")
struct MediaPreflightTests {
    @Test("A progressive file is probed with a two-byte range request and the final URL is handed to the player")
    func progressive() async throws {
        let (check, http) = preflight([
            "https://cdn.example/clip.mp4": .init(status: 206, headers: ["Content-Type": "video/mp4"], body: "ab", finalURL: "https://edge.example/clip.mp4"),
        ])
        let url = try await check.check(URL(string: "https://cdn.example/clip.mp4")!, mimeType: "video/mp4",
                                        networkAccess: NetworkAccessPolicy(allowsConstrainedNetworkAccess: false, allowsExpensiveNetworkAccess: false))
        #expect(url.absoluteString == "https://edge.example/clip.mp4")
        let request = try #require(http.requests.first)
        #expect(request.headers["Range"] == "bytes=0-1")
        #expect(request.validatesStatus == false)
        #expect(request.maxResponseBytes <= 64 * 1024)
        #expect(request.networkAccess == NetworkAccessPolicy(allowsConstrainedNetworkAccess: false, allowsExpensiveNetworkAccess: false))
    }

    @Test("A host that resolves to a private address is refused before any request")
    func dnsRebinding() async throws {
        let (check, http) = preflight([:])
        await #expect(throws: MediaPreflightError.self) {
            try await check.check(URL(string: "https://rebind.example/clip.mp4")!)
        }
        #expect(http.requests.isEmpty)
        do {
            _ = try await check.check(URL(string: "https://rebind.example/clip.mp4")!)
        } catch let MediaPreflightError.refused(reason) {
            #expect(reason.contains("rebind.example"))
        }
    }

    @Test("Unsafe references and switched-off providers are refused; the provider's own reason is kept")
    func refusedReferences() async throws {
        let (check, http) = preflight([:])
        for raw in ["http://cdn.example/a.mp4", "https://10.0.0.1/a.mp4", "https://demo.gwydion.invalid/a.mp4"] {
            await #expect(throws: MediaPreflightError.self) { try await check.check(URL(string: raw)!) }
        }
        await #expect(throws: MediaPreflightError.refused("Switched off")) {
            try await check.check(URL(string: "https://v.blocked.example/a.mp4")!, refusesDestination: refusesBlocked)
        }
        #expect(http.requests.isEmpty)
    }

    @Test("A redirect onto a switched-off provider or a rebinding host is refused")
    func redirectTargets() async throws {
        let (check, _) = preflight([
            "https://cdn.example/a.mp4": .init(status: 206, body: "ab", finalURL: "https://v.blocked.example/a.mp4"),
            "https://cdn.example/b.mp4": .init(status: 206, body: "ab", finalURL: "https://rebind.example/b.mp4"),
        ])
        await #expect(throws: MediaPreflightError.refused("Switched off")) {
            try await check.check(URL(string: "https://cdn.example/a.mp4")!, refusesDestination: refusesBlocked)
        }
        await #expect(throws: MediaPreflightError.self) { try await check.check(URL(string: "https://cdn.example/b.mp4")!) }
    }

    @Test("Network and status failures are failures, not refusals")
    func failures() async throws {
        let (check, _) = preflight([
            "https://cdn.example/gone.mp4": .init(status: 404),
        ])
        await #expect(throws: MediaPreflightError.failed(MediaPreflight.describe(status: 404))) {
            try await check.check(URL(string: "https://cdn.example/gone.mp4")!)
        }
        do {
            _ = try await check.check(URL(string: "https://cdn.example/offline.mp4")!)
            Issue.record("expected a failure")
        } catch let error as MediaPreflightError {
            guard case .failed = error else { Issue.record("expected .failed, got \(error)"); return }
        }
    }

    @Test("An HLS master playlist: every variant and rendition is fetched once and each segment is checked")
    func hlsMaster() async throws {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        360p/video.m3u8
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="en",URI="audio/en.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
        https://edge.example/720p/video.m3u8
        """
        let media = """
        #EXTM3U
        #EXT-X-TARGETDURATION:4
        #EXT-X-KEY:METHOD=AES-128,URI="https://keys.example/k1"
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:4.0,
        seg0.m4s
        #EXT-X-ENDLIST
        """
        let (check, http) = preflight([
            "https://video.example/watch/x/playlist.m3u8": .init(body: master, finalURL: "https://video.example/watch/x/playlist.m3u8"),
            "https://video.example/watch/x/360p/video.m3u8": .init(body: media),
            "https://video.example/watch/x/audio/en.m3u8": .init(body: media),
            "https://edge.example/720p/video.m3u8": .init(body: media),
        ])
        let url = try await check.check(URL(string: "https://video.example/watch/x/playlist.m3u8")!)
        #expect(url.absoluteString == "https://video.example/watch/x/playlist.m3u8")
        #expect(http.requests.count == 4)
        #expect(http.requests.allSatisfy { $0.headers["Range"] == nil })
    }

    @Test("HLS is refused when any URI (segment, key, variant, nested segment) is unsafe")
    func hlsRefusals() async throws {
        func playlist(_ line: String) -> String { "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\n\(line)\n" }
        let cases: [(String, String)] = [
            ("segment over http", playlist("http://cdn.example/seg.ts")),
            ("segment on a private address", playlist("https://192.168.0.2/seg.ts")),
            ("segment on a rebinding host", playlist("https://rebind.example/seg.ts")),
            ("segment on a switched-off provider", playlist("https://v.blocked.example/seg.ts")),
            ("key on loopback", "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"https://127.0.0.1/key\"\n#EXTINF:4,\nseg.ts\n"),
            ("FairPlay key scheme", "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://key\"\n#EXTINF:4,\nseg.ts\n"),
            ("content steering server", "#EXTM3U\n#EXT-X-CONTENT-STEERING:SERVER-URI=\"https://10.1.1.1/steer\"\n"),
            ("variable substitution", "#EXTM3U\n#EXT-X-DEFINE:QUERYPARAM=\"h\"\n#EXTINF:4,\nhttps://{$h}/seg.ts\n"),
            ("variant on a private address", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://10.0.0.9/v.m3u8\n"),
            ("not a playlist", "<html>hello</html>"),
        ]
        for (name, body) in cases {
            let (check, _) = preflight(["https://video.example/p.m3u8": .init(body: body)])
            do {
                _ = try await check.check(URL(string: "https://video.example/p.m3u8")!, refusesDestination: refusesBlocked)
                Issue.record("\(name) was not refused")
            } catch let error as MediaPreflightError {
                guard case .refused = error else { Issue.record("\(name): expected .refused, got \(error)"); continue }
            }
        }

        // A nested variant playlist with an unsafe segment, and one that nests yet another playlist.
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8\n"
        for nested in [playlist("https://169.254.169.254/seg.ts"), master] {
            let (check, _) = preflight([
                "https://video.example/p.m3u8": .init(body: master),
                "https://video.example/v.m3u8": .init(body: nested),
            ])
            await #expect(throws: MediaPreflightError.self) { try await check.check(URL(string: "https://video.example/p.m3u8")!) }
        }
    }

    @Test("A stream recognised only by its content type or body is checked as a playlist")
    func hlsBySniffing() async throws {
        let (check, http) = preflight([
            "https://video.example/stream": .init(status: 206, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: "#E",
                                                  finalURL: "https://video.example/stream/index"),
            "https://video.example/stream/index": .init(body: "#EXTM3U\n#EXTINF:4,\nhttps://10.0.0.1/seg.ts\n"),
        ])
        await #expect(throws: MediaPreflightError.self) { try await check.check(URL(string: "https://video.example/stream")!) }
        #expect(http.requests.count == 2)
    }

    @Test("Too many nested playlists are refused rather than fetched")
    func tooManyVariants() async throws {
        let variants = (0...MediaPreflight.maxNestedPlaylists).map { "#EXT-X-STREAM-INF:BANDWIDTH=\($0)\nv\($0).m3u8" }
        let (check, http) = preflight(["https://video.example/p.m3u8": .init(body: "#EXTM3U\n" + variants.joined(separator: "\n"))])
        await #expect(throws: MediaPreflightError.self) { try await check.check(URL(string: "https://video.example/p.m3u8")!) }
        #expect(http.requests.count == 1)
    }

    @Test("Playlist URIs resolve against the playlist URL; attributes ending in URI are found")
    func playlistParsing() throws {
        let text = """
        #EXTM3U
        # a comment with URI="https://ignored.example/"
        #EXT-X-SESSION-DATA:DATA-ID="x",URI="data.json"
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI="iframe.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="avc1.4d401f,mp4a.40.2"
        ../v/index.m3u8
        """
        let playlist = try HLSPlaylist(data: Data(text.utf8), baseURL: URL(string: "https://video.example/a/b/master.m3u8")!)
        #expect(playlist.playlistURIs.map(\.absoluteString) == ["https://video.example/a/b/iframe.m3u8", "https://video.example/a/v/index.m3u8"])
        #expect(playlist.mediaURIs.map(\.absoluteString) == ["https://video.example/a/b/data.json"])
        #expect(HLSPlaylist.looksLikePlaylist(url: URL(string: "https://x.example/p.M3U8")!, mimeType: nil))
        #expect(HLSPlaylist.looksLikePlaylist(url: URL(string: "https://x.example/p")!, mimeType: "application/vnd.apple.mpegurl"))
        #expect(!HLSPlaylist.looksLikePlaylist(url: URL(string: "https://x.example/p.mp4")!, mimeType: "video/mp4"))
    }
}
