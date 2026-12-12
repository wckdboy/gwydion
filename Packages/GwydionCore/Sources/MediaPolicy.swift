import Foundation

/// Which video and audio references may be streamed in the app (issue #44). Anything rejected here is
/// never handed to a player; the item keeps a link to the original instead.
///
/// Playable: `https` only (never `http`, `data:` or `file:`), a host, no embedded credentials, no private
/// or local network host, and not a reserved name that can never resolve (`.invalid`, RFC 2606).
public enum MediaReferencePolicy {
    /// The URL when a player may stream it, otherwise `nil`.
    public static func playableURL(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil,
              !URLValidator.isLocalOrPrivateHost(host),
              host != "invalid", !host.hasSuffix(".invalid")
        else { return nil }
        return url
    }

    /// Containers AVFoundation does not play (WebM, Ogg). A source may offer them next to an MP4 rendition;
    /// prefer the other one. Undeclared types are assumed playable and the player reports a failure.
    public static func isLikelyPlayable(mimeType: String?, url: URL?) -> Bool {
        if let mime = mimeType?.lowercased().trimmingCharacters(in: .whitespaces), !mime.isEmpty {
            if mime.contains("webm") || mime.contains("ogg") || mime.hasPrefix("video/x-matroska") { return false }
            return true
        }
        let ext = url?.pathExtension.lowercased() ?? ""
        return !["webm", "ogv", "ogg", "oga", "mkv"].contains(ext)
    }
}

/// "Play video" in Settings → Images and video. Video only ever starts on a tap; this decides whether that tap
/// streams straight away or first explains why it is held back.
public enum VideoPlaybackSetting: String, CaseIterable, Identifiable, Sendable, Codable {
    /// Never stream without asking (each video offers "Play anyway").
    case off
    /// Default: stream on Wi-Fi and wired networks, ask first on cellular or in Low Data Mode.
    case wifiOnly
    /// Stream on any network except in Low Data Mode.
    case always

    public var id: String { rawValue }
}

/// The current network path, as the system reports it (`NWPath.isExpensive` / `isConstrained`).
public struct NetworkPathConditions: Sendable, Equatable, Hashable {
    /// Cellular, or a personal hotspot.
    public var isExpensive: Bool
    /// Low Data Mode.
    public var isConstrained: Bool

    public init(isExpensive: Bool = false, isConstrained: Bool = false) {
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public static let unconstrained = NetworkPathConditions()
}

/// Why a tap on a video or audio attachment did not start streaming.
public enum MediaBlockReason: String, Sendable, Equatable {
    /// "Load images" is off: no media host is contacted without an explicit second tap.
    case mediaOff
    /// "Play video" is off.
    case playbackOff
    /// On cellular while "Play video" is Wi-Fi only.
    case cellular
    /// Low Data Mode is on.
    case lowDataMode
}

public enum MediaPlaybackDecision: Sendable, Equatable {
    /// Stream, with these network permissions for the player (`AVURLAsset` network-access options).
    case play(allowsExpensiveNetworkAccess: Bool, allowsConstrainedNetworkAccess: Bool)
    /// Held back; the UI explains why and offers "Play anyway".
    case blocked(MediaBlockReason)
    /// The reference fails `MediaReferencePolicy`; it is never streamed. Offer the original instead.
    case unavailable
}

/// Pure decision for a tap on a video or audio attachment. No autoplay: this is only asked after a tap.
public enum MediaPlaybackPolicy {
    /// - Parameters:
    ///   - loadImages: the "Load images" setting; off means no media host is contacted unasked.
    ///   - setting: "Play video".
    ///   - path: the current network path.
    ///   - userOverride: the user tapped "Play anyway" for this attachment.
    public static func decide(
        url: URL,
        loadImages: Bool,
        setting: VideoPlaybackSetting,
        path: NetworkPathConditions,
        userOverride: Bool = false
    ) -> MediaPlaybackDecision {
        guard MediaReferencePolicy.playableURL(url) != nil else { return .unavailable }
        if userOverride {
            // An explicit second tap: stream on whatever network the device has, Low Data Mode included.
            return .play(allowsExpensiveNetworkAccess: true, allowsConstrainedNetworkAccess: true)
        }
        guard loadImages else { return .blocked(.mediaOff) }
        switch setting {
        case .off:
            return .blocked(.playbackOff)
        case .wifiOnly:
            if path.isConstrained { return .blocked(.lowDataMode) }
            if path.isExpensive { return .blocked(.cellular) }
            return .play(allowsExpensiveNetworkAccess: false, allowsConstrainedNetworkAccess: false)
        case .always:
            if path.isConstrained { return .blocked(.lowDataMode) }
            return .play(allowsExpensiveNetworkAccess: true, allowsConstrainedNetworkAccess: false)
        }
    }
}

/// Parses declared media durations: plain seconds (`"88"`, `"88.65"`) or clock time (`"1:28"`, `"0:01:28.65"`),
/// as used by Media RSS, `itunes:duration` and Mastodon's `meta.length`. Values outside `Attachment.durationRange`
/// (zero, or more than seven days, such as `1e20`) are `nil`.
public enum MediaDurationParser {
    public static func seconds(_ raw: String?) -> Double? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            // Only the last component may be fractional; earlier ones are whole minutes or hours.
            guard let value = Double(part), value >= 0, value.isFinite,
                  index == parts.count - 1 || value == value.rounded(),
                  index == 0 || value < 60
            else { return nil }
            total = total * 60 + value
        }
        return Attachment.validDuration(total)
    }
}
