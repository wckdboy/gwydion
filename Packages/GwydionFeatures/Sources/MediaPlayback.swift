import AVFoundation
import Foundation
import GwydionCore
import GwydionNetworking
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
    /// Platforms the app does not contact (YouTube while switched off, Reddit), for the stream and every host the
    /// preflight sees after it (redirects, playlist entries).
    var availability = ProviderAvailability(youTubeEnabled: false)

    func decide(for url: URL, userOverride: Bool) -> MediaPlaybackDecision {
        MediaPlaybackPolicy.decide(url: url, loadImages: loadImages, setting: setting, path: path, userOverride: userOverride)
    }

    /// Why the app must not contact `url`, with the provider's own explanation, or `nil`.
    func refusal(for url: URL) -> String? {
        availability.refusal(for: url)
    }
}

extension EnvironmentValues {
    /// Settings and network path for media playback; the defaults are only for previews.
    @Entry var gwydionMediaPlayback = MediaPlaybackContext()
    /// The stream check run before every playback (`AppModel.mediaPreflight`); the default is only for previews.
    @Entry var gwydionMediaPreflight = MediaPreflight(http: URLSessionHTTPClient(policy: .default))
}

/// A player and, for a looping clip, the looper that keeps it repeating (it must stay alive while it plays).
@MainActor
final class PreparedPlayer {
    let player: AVPlayer
    private let looper: AVPlayerLooper?
    /// True while this player shows in Picture in Picture (issue #50). The inline view may then go away (paging on,
    /// closing a sheet) without stopping it; the player ends when PiP ends instead.
    var isInPictureInPicture = false
    /// Set when the inline view went away during PiP: stop and release the audio session once PiP closes.
    var endsWithPictureInPicture = false

    init(player: AVPlayer, looper: AVPlayerLooper?) {
        self.player = player
        self.looper = looper
    }

    func stop() {
        looper?.disableLooping()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

#if os(iOS)
/// Players kept alive by Picture in Picture after their inline view went away. Released when PiP closes.
@MainActor
enum PictureInPictureKeeper {
    private static var kept: [ObjectIdentifier: PreparedPlayer] = [:]

    static func keep(_ prepared: PreparedPlayer) {
        prepared.endsWithPictureInPicture = true
        kept[ObjectIdentifier(prepared)] = prepared
    }

    /// PiP closed: a player whose view is gone stops now and gives up the audio session.
    static func pictureInPictureEnded(_ prepared: PreparedPlayer) {
        prepared.isInPictureInPicture = false
        guard prepared.endsWithPictureInPicture else { return }
        prepared.endsWithPictureInPicture = false
        prepared.stop()
        MediaAudioSession.end()
        kept[ObjectIdentifier(prepared)] = nil
    }
}
#endif

/// Builds the player for one attachment after the user tapped play and `MediaPreflight` passed. Streams through
/// `AVPlayer` only (nothing is written to disk), sends no cookies, and passes the decision's network permissions to
/// the system so a Wi-Fi-only stream stops rather than moving to cellular.
enum MediaPlayerFactory {
    /// - Parameters:
    ///   - url: the preflight's final URL.
    ///   - loops: a GIF-style clip: muted, repeating, and still only this one item.
    @MainActor
    static func player(for url: URL, allowsExpensive: Bool, allowsConstrained: Bool, loops: Bool = false) -> PreparedPlayer? {
        // Checked again here: nothing reaches a player without passing the policy.
        guard let url = MediaReferencePolicy.playableURL(url) else { return nil }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetHTTPCookiesKey: [HTTPCookie](),
            AVURLAssetAllowsExpensiveNetworkAccessKey: allowsExpensive,
            AVURLAssetAllowsConstrainedNetworkAccessKey: allowsConstrained,
            AVURLAssetHTTPUserAgentKey: GwydionUserAgent.value,
        ])
        let item = AVPlayerItem(asset: asset)
        if loops {
            let queue = AVQueuePlayer()
            queue.isMuted = true
            let looper = AVPlayerLooper(player: queue, templateItem: item)
            return PreparedPlayer(player: queue, looper: looper)
        }
        let player = AVPlayer(playerItem: item)
        // No autoplay chain: playback stops at the end of this item and nothing else is queued.
        player.actionAtItemEnd = .pause
        return PreparedPlayer(player: player, looper: nil)
    }
}

#if os(iOS)
/// The app's audio session while something plays (iOS). A tapped video or audio uses `.playback` /
/// `.moviePlayback`, so its sound plays with the silent switch on; a muted looping clip uses `.ambient` and leaves
/// other apps' audio alone. When the last player stops the session is deactivated with
/// `.notifyOthersOnDeactivation`, so interrupted audio can resume. The audio background mode exists only for
/// Picture in Picture (issue #50) and for Listen (issue #54): a video the user tapped may continue in PiP, and an
/// article the user asked to hear keeps being read; nothing starts on its own.
///
/// Video and Listen never talk over each other: each announces itself when it starts making sound
/// (`ownerDidChange`), and the other pauses.
@MainActor
enum MediaAudioSession {
    private static var activePlayers = 0

    /// Who just started making sound.
    enum Owner: String {
        case video, speech
    }

    /// Posted on the main thread with `ownerKey` set to an `Owner` raw value.
    nonisolated static let ownerDidChange = Notification.Name("app.gwydion.audioOwnerDidChange")
    nonisolated static let ownerKey = "owner"

    static func begin(silent: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if silent {
                // A muted loop never downgrades a session that is already playing sound (a tapped video, or Listen
                // reading in the background); it only sets `.ambient` when nothing else holds the session.
                if activePlayers == 0 { try session.setCategory(.ambient, mode: .default) }
            } else {
                try session.setCategory(.playback, mode: .moviePlayback)
            }
            try session.setActive(true)
        } catch {
            // Playback still works with the default session; only the silent-switch behaviour differs.
        }
        activePlayers += 1
        if !silent { announce(.video) }
    }

    /// Listen (issue #54): spoken audio, so other apps' audio is interrupted rather than mixed, and the system
    /// treats it as speech (for example when it pauses for navigation prompts).
    static func beginSpeech() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch {
            // Speech still plays with the default session; only background and silent-switch behaviour differ.
        }
        activePlayers += 1
    }

    /// Tells the other kind of playback to pause. Also used when a paused video or reading resumes.
    static func announce(_ owner: Owner) {
        if owner == .speech {
            // A video's session mode may still be set; reading is spoken audio again.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        } else {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        }
        NotificationCenter.default.post(name: ownerDidChange, object: nil, userInfo: [ownerKey: owner.rawValue])
    }

    static func end() {
        guard activePlayers > 0 else { return }
        activePlayers -= 1
        guard activePlayers == 0 else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif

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
        // `Attachment` already drops anything outside its range; checked again because `Duration` traps on overflow.
        guard let durationSeconds = Attachment.validDuration(durationSeconds) else { return nil }
        let duration = Duration.seconds(durationSeconds.rounded())
        return durationSeconds >= 3600
            ? duration.formatted(.time(pattern: .hourMinuteSecond))
            : duration.formatted(.time(pattern: .minuteSecond))
    }
}
