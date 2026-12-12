import Foundation
import GwydionCore

/// The User-Agent every request the app makes sends, from the HTTP clients and the media player alike.
public enum GwydionUserAgent {
    public static let value = "Gwydion/0.1"
}

/// Why a video or audio stream was not handed to the player (issue #44, review of PR #46).
public enum MediaPreflightError: Error, Equatable, Sendable {
    /// Unsafe: not https, a private or local address (directly, through DNS or after a redirect), a provider the
    /// app does not contact, or a streaming playlist that points at any of those. The UI offers the original.
    case refused(String)
    /// The stream could not be checked (offline, a server error, an unusable response). The UI offers a retry.
    case failed(String)
}

/// Checks a stream before `AVPlayer` sees it. AVFoundation resolves hosts and follows redirects itself, so it would
/// skip the DNS check and the per-hop revalidation the app's HTTP clients do. This preflight closes most of that gap:
///
/// 1. The reference must pass `MediaReferencePolicy`, the caller's destination rule (providers the user switched
///    off) and the DNS check (`AddressGuard`).
/// 2. A `GET` with `Range: bytes=0-1` goes through the strict `HTTPClient` (`URLSessionHTTPClient`), which
///    revalidates and resolves every redirect hop; the final URL is checked again and is what the player gets.
/// 3. An HLS playlist (`.m3u8`, `application/vnd.apple.mpegurl`) is fetched through the same client and every URI in
///    it (segments, keys, maps, renditions, variants), resolved against the playlist URL, must pass the same checks.
///    Variant and rendition playlists are fetched and checked one level deep; a deeper nesting is refused.
///
/// Residual risk (ADR-0005): the player fetches again after this check, so a server could answer it differently
/// (another redirect, a changed live playlist), and DNS can change between the check and the player's connection.
public struct MediaPreflight: Sendable {
    /// Largest playlist the preflight reads.
    public static let maxPlaylistBytes = 2 * 1024 * 1024
    /// Most variant and rendition playlists one master playlist may reference.
    public static let maxNestedPlaylists = 24

    private let http: any HTTPClient
    private let resolver: any HostResolver

    /// - Parameter http: the strict SSRF-safe client (never the local-sources policy).
    public init(http: any HTTPClient, resolver: any HostResolver = SystemHostResolver()) {
        self.http = http
        self.resolver = resolver
    }

    /// The URL to hand the player, or throws `MediaPreflightError`.
    /// - Parameters:
    ///   - mimeType: the type the source declared, used only to recognise HLS early.
    ///   - refusesDestination: why the app must not contact a URL (providers switched off), or `nil`.
    public func check(
        _ url: URL,
        mimeType: String? = nil,
        networkAccess: NetworkAccessPolicy = .unrestricted,
        refusesDestination: @escaping @Sendable (URL) -> String? = { _ in nil }
    ) async throws -> URL {
        var run = Run(preflight: self, networkAccess: networkAccess, refusesDestination: refusesDestination)
        try await run.checkReference(url)
        if HLSPlaylist.looksLikePlaylist(url: url, mimeType: mimeType) {
            return try await run.checkPlaylist(at: url, nested: false)
        }
        let probe = try await run.fetch(url, headers: ["Range": "bytes=0-1", "Accept": "*/*"], maxBytes: 64 * 1024)
        guard [200, 206].contains(probe.statusCode) else {
            throw MediaPreflightError.failed(Self.describe(status: probe.statusCode))
        }
        try await run.checkReference(probe.finalURL)
        let contentType = probe.headerValue(for: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("mpegurl") || probe.body.starts(with: Data("#E".utf8)) {
            return try await run.checkPlaylist(at: probe.finalURL, nested: false)
        }
        return probe.finalURL
    }

    static func describe(status: Int) -> String {
        String(localized: "The server answered HTTP \(status).", bundle: .module)
    }

    /// State for one check: which hosts already passed the DNS check.
    private struct Run {
        let preflight: MediaPreflight
        let networkAccess: NetworkAccessPolicy
        let refusesDestination: @Sendable (URL) -> String?
        var resolvedHosts: Set<String> = []

        init(preflight: MediaPreflight, networkAccess: NetworkAccessPolicy, refusesDestination: @escaping @Sendable (URL) -> String?) {
            self.preflight = preflight
            self.networkAccess = networkAccess
            self.refusesDestination = refusesDestination
        }

        /// https, public host, the destination rule and the DNS check (once per host).
        mutating func checkReference(_ url: URL) async throws {
            guard MediaReferencePolicy.playableURL(url) != nil else {
                throw MediaPreflightError.refused(String(localized: "The stream is not offered over a secure connection from a public server.", bundle: .module))
            }
            if let reason = refusesDestination(url) { throw MediaPreflightError.refused(reason) }
            guard let host = url.host?.lowercased(), !resolvedHosts.contains(host) else { return }
            do {
                try await AddressGuard.check(url, policy: .default, resolver: preflight.resolver)
            } catch let error as GwydionError {
                throw Self.map(error)
            }
            resolvedHosts.insert(host)
        }

        func fetch(_ url: URL, headers: [String: String], maxBytes: Int) async throws -> HTTPResponse {
            do {
                return try await preflight.http.perform(HTTPRequest(
                    url: url,
                    headers: headers,
                    timeoutInterval: 15,
                    maxResponseBytes: maxBytes,
                    validatesStatus: false,
                    networkAccess: networkAccess
                ))
            } catch let error as GwydionError {
                throw Self.map(error)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw MediaPreflightError.failed(error.localizedDescription)
            }
        }

        /// Fetches the playlist, checks its final URL and every URI in it; returns the final URL.
        mutating func checkPlaylist(at url: URL, nested: Bool) async throws -> URL {
            let response = try await fetch(
                url,
                headers: ["Accept": "application/vnd.apple.mpegurl, application/x-mpegurl, audio/mpegurl;q=0.9, */*;q=0.1"],
                maxBytes: MediaPreflight.maxPlaylistBytes
            )
            guard (200...299).contains(response.statusCode) else {
                throw MediaPreflightError.failed(MediaPreflight.describe(status: response.statusCode))
            }
            try await checkReference(response.finalURL)
            let playlist: HLSPlaylist
            do {
                playlist = try HLSPlaylist(data: response.body, baseURL: response.finalURL)
            } catch {
                throw MediaPreflightError.refused(String(localized: "The streaming playlist could not be checked.", bundle: .module))
            }
            if nested, !playlist.playlistURIs.isEmpty {
                throw MediaPreflightError.refused(String(localized: "The streaming playlist nests playlists too deeply to be checked.", bundle: .module))
            }
            for uri in playlist.mediaURIs {
                try await checkReference(uri)
            }
            if !nested {
                guard playlist.playlistURIs.count <= MediaPreflight.maxNestedPlaylists else {
                    throw MediaPreflightError.refused(String(localized: "The streaming playlist references too many playlists to be checked.", bundle: .module))
                }
                for uri in playlist.playlistURIs {
                    try await checkReference(uri)
                    _ = try await checkPlaylist(at: uri, nested: true)
                }
            }
            return response.finalURL
        }

        static func map(_ error: GwydionError) -> MediaPreflightError {
            switch error {
            case let .unsafeURL(reason): .refused(reason)
            case let .unsupported(reason): .refused(reason)
            default: .failed(error.errorDescription ?? error.localizedDescription)
            }
        }
    }
}

/// The URIs in an HLS playlist (RFC 8216), for the preflight. Not a player: it only finds every URI a player could
/// request, resolved against the playlist's URL.
public struct HLSPlaylist: Sendable, Equatable {
    /// Variant (`EXT-X-STREAM-INF`), rendition (`EXT-X-MEDIA`) and I-frame playlists a master playlist references.
    public private(set) var playlistURIs: [URL] = []
    /// Everything else: media segments, keys, maps, parts, preload hints, rendition reports, session data and keys,
    /// content steering servers.
    public private(set) var mediaURIs: [URL] = []

    public enum ParseError: Error, Equatable {
        /// Not UTF-8, or the first line is not `#EXTM3U`.
        case notAPlaylist
        /// A URI that cannot be resolved, or one built from `EXT-X-DEFINE` variables, which cannot be checked.
        case uncheckableURI(String)
    }

    /// `.m3u8` / `.m3u`, or a declared HLS MIME type.
    public static func looksLikePlaylist(url: URL, mimeType: String?) -> Bool {
        if let mime = mimeType?.lowercased(), mime.contains("mpegurl") { return true }
        return ["m3u8", "m3u"].contains(url.pathExtension.lowercased())
    }

    /// Tags whose `URI` attribute names another playlist.
    private static let playlistTags = ["#EXT-X-MEDIA:", "#EXT-X-I-FRAME-STREAM-INF:"]

    public init(data: Data, baseURL: URL) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw ParseError.notAPlaylist }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let body = lines.drop { $0.isEmpty }
        guard let first = body.first, first.hasPrefix("#EXTM3U") else { throw ParseError.notAPlaylist }
        var nextIsVariant = false
        for line in body.dropFirst() where !line.isEmpty {
            if line.hasPrefix("#") {
                guard line.hasPrefix("#EXT") else { continue } // a comment
                let isPlaylistTag = Self.playlistTags.contains { line.hasPrefix($0) }
                for value in Self.uriAttributes(in: line) {
                    let url = try Self.resolve(value, against: baseURL)
                    if isPlaylistTag { playlistURIs.append(url) } else { mediaURIs.append(url) }
                }
                if line.hasPrefix("#EXT-X-STREAM-INF:") { nextIsVariant = true }
                continue
            }
            let url = try Self.resolve(line, against: baseURL)
            if nextIsVariant { playlistURIs.append(url) } else { mediaURIs.append(url) }
            nextIsVariant = false
        }
    }

    /// Values of every attribute whose name ends in `URI` (`URI`, `SERVER-URI`), quoted as RFC 8216 requires.
    static func uriAttributes(in line: String) -> [String] {
        guard let colon = line.firstIndex(of: ":") else { return [] }
        var values: [String] = []
        var rest = line[line.index(after: colon)...]
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            var after = rest[rest.index(after: equals)...]
            var value: Substring
            if after.first == "\"" {
                after = after.dropFirst()
                let close = after.firstIndex(of: "\"") ?? after.endIndex
                value = after[..<close]
                rest = close < after.endIndex ? after[after.index(after: close)...] : after[after.endIndex...]
            } else {
                let comma = after.firstIndex(of: ",") ?? after.endIndex
                value = after[..<comma]
                rest = after[comma...]
            }
            if name.uppercased().hasSuffix("URI") { values.append(String(value)) }
        }
        return values
    }

    static func resolve(_ value: String, against base: URL) throws -> URL {
        // `EXT-X-DEFINE` substitution (`{$name}`) could assemble any host after this check.
        guard !value.contains("{$"), let url = URL(string: value, relativeTo: base)?.absoluteURL else {
            throw ParseError.uncheckableURI(value)
        }
        return url
    }
}
