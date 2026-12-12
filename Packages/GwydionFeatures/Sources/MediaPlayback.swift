import AVFoundation
import Foundation
import GwydionCore
import Network
import Observation
import SwiftUI

/// The current network path (cellular, Low Data Mode) for media decisions, from `NWPathMonitor` (issue #44).
/// Until the first update arrives the path counts as cellular, so a tap that early waits rather than streams.
@MainActor
@Observable
final class NetworkPathObserver {
    private(set) var conditions = NetworkPathConditions(isExpensive: true, isConstrained: false)
    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let conditions = NetworkPathConditions(isExpensive: path.isExpensive, isConstrained: path.isConstrained)
            Task { @MainActor in self?.conditions = conditions }
        }
        monitor.start(queue: DispatchQueue(label: "app.gwydion.network-path", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }
}

/// Everything a video or audio view needs to decide what a tap does.
struct MediaPlaybackContext: Equatable {
    var loadImages = true
    var setting: VideoPlaybackSetting = .wifiOnly
    var path: NetworkPathConditions = .unconstrained

    func decide(for url: URL, userOverride: Bool) -> MediaPlaybackDecision {
        MediaPlaybackPolicy.decide(url: url, loadImages: loadImages, setting: setting, path: path, userOverride: userOverride)
    }
}

extension EnvironmentValues {
    /// Settings and network path for media playback; the defaults are only for previews.
    @Entry var gwydionMediaPlayback = MediaPlaybackContext()
}

/// Builds the player for one attachment after the user tapped play. Streams through `AVPlayer` only (nothing is
/// written to disk), sends no cookies, and passes the decision's network permissions to the system so a
/// Wi-Fi-only stream stops rather than moving to cellular.
enum MediaPlayerFactory {
    static func player(for url: URL, allowsExpensive: Bool, allowsConstrained: Bool) -> AVPlayer? {
        // Checked again here: nothing reaches a player without passing the policy.
        guard let url = MediaReferencePolicy.playableURL(url) else { return nil }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetHTTPCookiesKey: [HTTPCookie](),
            AVURLAssetAllowsExpensiveNetworkAccessKey: allowsExpensive,
            AVURLAssetAllowsConstrainedNetworkAccessKey: allowsConstrained,
            AVURLAssetHTTPUserAgentKey: "Gwydion/0.1",
        ])
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        // No autoplay chain: playback stops at the end of this item and nothing else is queued.
        player.actionAtItemEnd = .pause
        return player
    }
}

extension MediaBlockReason {
    /// Calm, specific explanation shown under "Video not loaded".
    var explanation: Text {
        switch self {
        case .mediaOff:
            Text("Load images is off, so media is not downloaded.", bundle: .module)
        case .playbackOff:
            Text("Play video is set to Ask each time in Settings.", bundle: .module)
        case .cellular:
            Text("You are on cellular. Video plays on Wi-Fi unless you choose otherwise in Settings.", bundle: .module)
        case .lowDataMode:
            Text("Low Data Mode is on.", bundle: .module)
        }
    }
}

extension Attachment {
    /// "1:28" or "1:02:03" for a declared duration; `nil` without one.
    var formattedDuration: String? {
        guard let durationSeconds else { return nil }
        let duration = Duration.seconds(durationSeconds.rounded())
        return durationSeconds >= 3600
            ? duration.formatted(.time(pattern: .hourMinuteSecond))
            : duration.formatted(.time(pattern: .minuteSecond))
    }
}
