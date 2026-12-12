import Foundation
import GwydionCore
import Synchronization
import Testing
@testable import GwydionNetworking

// HLS playlists are untrusted: every URI a player could request must be found and checked (issue #52).

private let playlistURL = URL(string: "https://cdn.example/live/master.m3u8")!

/// URIs the generator mixes in, and whether the preflight must refuse a playlist containing them.
private let uriPool: [(String, Bool)] = [
    ("seg-1.ts", false), ("../other/seg.ts", false), ("/abs/path.ts", false), ("https://edge.example/s.ts", false),
    ("https://edge.example/key.bin", false), ("//cdn2.example/x.ts", false),
    ("http://edge.example/s.ts", true), ("https://127.0.0.1/s.ts", true), ("https://[::1]/k", true),
    ("https://169.254.169.254/latest", true), ("https://localhost/s.ts", true), ("https://0x7f.1/s.ts", true),
    ("https://rebind.example/s.ts", true), ("data:application/octet-stream;base64,AAAA", true), ("file:///etc/passwd", true),
]

/// Tags whose `URI` attribute names a resource, with the attribute list around it.
private let uriTags = [
    "#EXT-X-KEY:METHOD=AES-128,URI=\"%@\",IV=0x0123", "#EXT-X-MAP:URI=\"%@\",BYTERANGE=\"1@0\"",
    "#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI=\"%@\"", "#EXT-X-PART:DURATION=1.0,URI=\"%@\"",
    "#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"%@\"", "#EXT-X-RENDITION-REPORT:URI=\"%@\",LAST-MSN=1",
    "#EXT-X-SESSION-DATA:DATA-ID=\"x\",URI=\"%@\"", "#EXT-X-CONTENT-STEERING:SERVER-URI=\"%@\"",
    "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"en\",URI=\"%@\"", "#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI=\"%@\"",
]

private struct FuzzResolver: HostResolver {
    func resolve(_ host: String) async throws -> [IPAddress] {
        host == "rebind.example" ? [.v4(10 << 24 | 5)] : [.v4(93 << 24 | 184 << 16 | 216 << 8 | 34)]
    }
}

/// Serves `master` at the playlist URL and a clean media playlist everywhere else.
private final class PlaylistHTTP: HTTPClient, Sendable {
    let master: String

    init(master: String) { self.master = master }

    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        // The preflight fetches only playlists (never segments), so every other URL is a nested playlist.
        let body = request.url == playlistURL ? master : "#EXTM3U\n#EXTINF:1,\nsegment.ts\n"
        return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data(body.utf8), finalURL: request.url)
    }
}

/// A random playlist built from `uriPool`, and whether it contains a URI the preflight must refuse.
private func randomPlaylist(using rng: inout SeededGenerator) -> (text: String, unsafe: Bool, uris: [String]) {
    var lines = ["#EXTM3U", "#EXT-X-VERSION:7"]
    var unsafe = false
    var uris: [String] = []
    for _ in 0..<Int.random(in: 1...8, using: &rng) {
        let (uri, refused) = uriPool.randomElement(using: &rng)!
        uris.append(uri)
        unsafe = unsafe || refused
        switch Int.random(in: 0..<4, using: &rng) {
        case 0: lines += ["#EXTINF:4.0,title", uri]
        case 1: lines += ["#EXT-X-STREAM-INF:BANDWIDTH=1000,RESOLUTION=640x360", uri.hasSuffix(".ts") ? uri.replacingOccurrences(of: ".ts", with: ".m3u8") : uri]
        default: lines.append(String(format: uriTags.randomElement(using: &rng)!, uri))
        }
        if Bool.random(using: &rng) { lines.append("# a comment with https://127.0.0.1/ in it") }
    }
    let separator = ["\n", "\r\n", "\r"].randomElement(using: &rng)!
    return (lines.joined(separator: separator), unsafe, uris)
}

@Suite("HLS playlist fuzzing")
struct MediaPreflightFuzzTests {
    @Test("Every URI of a generated playlist is found")
    func everyURIIsFound() throws {
        var rng = SeededGenerator(seed: 0x4C50_0000)
        for round in 0..<2_000 {
            let (text, _, uris) = randomPlaylist(using: &rng)
            let playlist: HLSPlaylist
            do {
                playlist = try HLSPlaylist(data: Data(text.utf8), baseURL: playlistURL)
            } catch {
                Issue.record("round \(round): a valid playlist was refused: \(error)\n\(text)")
                continue
            }
            let found = Set((playlist.mediaURIs + playlist.playlistURIs).map(\.absoluteString))
            for uri in uris {
                let variants = [uri, uri.replacingOccurrences(of: ".ts", with: ".m3u8")]
                let resolved = variants.compactMap { URL(string: $0, relativeTo: playlistURL)?.absoluteURL.absoluteString }
                #expect(resolved.contains(where: found.contains), "round \(round): \(uri) missing from \(found)")
            }
        }
    }

    @Test("The preflight refuses a playlist exactly when one of its URIs is unsafe", arguments: 0..<2)
    func preflightRefusesUnsafeURIs(seed: UInt64) async throws {
        var rng = SeededGenerator(seed: 0x4C50_0100 + seed)
        for round in 0..<150 {
            let (text, unsafe, _) = randomPlaylist(using: &rng)
            let preflight = MediaPreflight(http: PlaylistHTTP(master: text), resolver: FuzzResolver())
            do {
                let url = try await preflight.check(playlistURL, mimeType: "application/vnd.apple.mpegurl")
                #expect(!unsafe, "round \(round): an unsafe playlist passed\n\(text)")
                #expect(url == playlistURL)
            } catch let error as MediaPreflightError {
                if case .refused = error {
                    #expect(unsafe, "round \(round): a safe playlist was refused\n\(text)")
                } else {
                    Issue.record("round \(round): \(error)")
                }
            }
        }
    }

    @Test("Mutated playlists never crash and parse in bounded time")
    func mutatedPlaylists() {
        var rng = SeededGenerator(seed: 0x4C50_0200)
        let dictionary = ["\n", "\r", "#EXT", "URI=\"", "\"", ",", "=", "{$host}", "#EXT-X-STREAM-INF:", "\u{2028}", "\u{0}", "https://", ":"]
        for _ in 0..<3_000 {
            let (text, _, _) = randomPlaylist(using: &rng)
            let bytes = Fuzz.mutate(Array(text.utf8), dictionary: dictionary.map { Array($0.utf8) }, using: &rng)
            if let playlist = try? HLSPlaylist(data: Data(bytes), baseURL: playlistURL) {
                for url in playlist.mediaURIs + playlist.playlistURIs {
                    #expect(url.absoluteURL == url)
                }
            }
        }
    }

    @Test("Huge and pathological playlists stay bounded")
    func pathological() {
        let manySegments = "#EXTM3U\n" + String(repeating: "#EXTINF:1,\nseg.ts\n", count: 50_000)
        #expect(Fuzz.seconds { _ = try? HLSPlaylist(data: Data(manySegments.utf8), baseURL: playlistURL) } < 3)
        let longAttributes = "#EXTM3U\n#EXT-X-KEY:" + String(repeating: "A=B,", count: 200_000) + "URI=\"k\"\n"
        #expect(Fuzz.seconds { _ = try? HLSPlaylist(data: Data(longAttributes.utf8), baseURL: playlistURL) } < 3)
        let equalsOnly = "#EXTM3U\n#EXT-X-KEY:" + String(repeating: "=", count: 200_000) + "\n"
        #expect(Fuzz.seconds { _ = try? HLSPlaylist(data: Data(equalsOnly.utf8), baseURL: playlistURL) } < 3)
        let unclosed = "#EXTM3U\n#EXT-X-KEY:URI=\"" + String(repeating: "a", count: 500_000) + "\n"
        #expect(Fuzz.seconds { _ = try? HLSPlaylist(data: Data(unclosed.utf8), baseURL: playlistURL) } < 3)
        #expect(throws: HLSPlaylist.ParseError.notAPlaylist) {
            try HLSPlaylist(data: Data([0xFF, 0xFE, 0x00]), baseURL: playlistURL)
        }
    }
}
