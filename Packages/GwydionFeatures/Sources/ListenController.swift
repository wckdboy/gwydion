import AVFoundation
import Foundation
import GwydionCore
import Observation
#if os(iOS)
import MediaPlayer
#endif

/// Reads one article aloud with the on-device `AVSpeechSynthesizer` (issue #54). Nothing is fetched or sent: the
/// text is the cached, sanitized article and the voices are the system's. One article at a time, from its title
/// to its last paragraph; it stops there and never starts the next item.
///
/// On iOS it holds the shared audio session as `.playback` / `.spokenAudio` through `MediaAudioSession`, so it
/// keeps reading in the background and with the silent switch on, pauses when a video starts (and pauses a playing
/// video when it starts), and shows on the Lock Screen with play/pause and paragraph skip. It pauses (and stays
/// paused until the user resumes) when headphones are unplugged, a call or Siri interrupts, or a video takes the
/// sound; while a video has the sound, the Lock Screen belongs to the video.
@MainActor
@Observable
final class ListenController {
    private(set) var script: ListenScript?
    private(set) var queue = SpeechQueue(count: 0)
    /// The speed multiplier (0.8×–2×), kept in the reading preferences.
    private(set) var speed: Double

    @ObservationIgnored private let onSpeedChange: (Double) -> Void
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var delegate: SpeechDelegate?
    /// The utterance whose callbacks count; callbacks for a stopped one are ignored.
    @ObservationIgnored private var currentUtterance: ObjectIdentifier?
    /// The last few utterances, kept alive so a new one can never reuse a stopped one's identity while its late
    /// callbacks may still arrive.
    @ObservationIgnored private var recentUtterances: [AVSpeechUtterance] = []
    /// Where the current utterance's text starts in its segment (after a speed change mid-paragraph) and how far
    /// it got, both in UTF-16 units (what the synthesizer reports), so each word callback is O(1).
    @ObservationIgnored private var segmentStartOffset = 0
    @ObservationIgnored private var spokenOffset = 0
    #if os(iOS)
    @ObservationIgnored private var holdsAudioSession = false
    /// False once a video took the sound; the next play or skip claims it back (and pauses that video).
    @ObservationIgnored private var ownsSound = false
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    #endif

    init(speed: Double = 1.0, onSpeedChange: @escaping (Double) -> Void = { _ in }) {
        self.speed = ListenSpeed.clamped(speed)
        self.onSpeedChange = onSpeedChange
    }

    // MARK: State for views

    /// Playing or paused: the now-playing strip shows.
    var isActive: Bool { script != nil && queue.isActive }
    var isPlaying: Bool { queue.status == .playing }

    func isListening(to itemID: String) -> Bool {
        isActive && script?.itemID == itemID
    }

    /// The reader paragraph being read, for highlighting (`nil` while the title is read).
    var currentParagraphIndex: Int? {
        guard isActive, let script, script.segments.indices.contains(queue.index) else { return nil }
        return script.segments[queue.index].paragraphIndex
    }

    /// 1-based position for "Paragraph 3 of 12" (title counted as part 1 when there is one).
    var position: (current: Int, total: Int) {
        (min(queue.index + 1, max(queue.count, 1)), queue.count)
    }

    // MARK: Commands

    /// Starts reading `script` from the top, replacing whatever was being read.
    func start(_ script: ListenScript) {
        _ = queue.stop()
        stopSynthesizer()
        self.script = script
        queue = SpeechQueue(count: script.segments.count)
        apply(queue.play())
    }

    func togglePlayPause() { apply(queue.togglePlayPause()) }
    func play() { apply(queue.play()) }
    func pause() { apply(queue.pause()) }
    /// Pauses mid-word: the headphones are gone, a call or Siri took over, or a video took the sound. Stays paused
    /// until the user resumes.
    private func pauseNow() {
        guard queue.pause() != nil else { return }
        synthesizer?.pauseSpeaking(at: .immediate)
        updateNowPlaying()
    }
    func skipForward() { apply(queue.skip(by: 1)) }
    func skipBack() { apply(queue.skip(by: -1)) }

    func stop() {
        apply(queue.stop())
        script = nil
    }

    /// A new speed takes effect at once: the current paragraph continues from the word it reached.
    func setSpeed(_ value: Double) {
        let clamped = ListenSpeed.clamped(value)
        guard clamped != speed else { return }
        speed = clamped
        onSpeedChange(clamped)
        if queue.status == .playing {
            speak(segment: queue.index, fromOffset: spokenOffset)
        }
        updateNowPlaying()
    }

    // MARK: Synthesizer

    private func apply(_ command: SpeechQueue.Command?) {
        guard let command else { return }
        switch command {
        case let .speak(index):
            speak(segment: index, fromOffset: 0)
        case .pause:
            synthesizer?.pauseSpeaking(at: .word)
        case .resume:
            claimAudio()
            if synthesizer?.isPaused == true {
                synthesizer?.continueSpeaking()
            } else {
                // Paused by an interruption that ended the utterance: say the segment again.
                speak(segment: queue.index, fromOffset: 0)
            }
        case let .stop(finished):
            stopSynthesizer()
            if finished { script = nil }
            releaseAudio()
        }
        updateNowPlaying()
    }

    private func speak(segment index: Int, fromOffset offset: Int) {
        guard let script, script.segments.indices.contains(index) else { return }
        let remainder = ListenText.remainder(of: script.segments[index].text, fromUTF16Offset: offset)
        let utterance = AVSpeechUtterance(string: remainder.text)
        utterance.rate = ListenSpeed.utteranceRate(for: speed)
        // With VoiceOver on, the synthesizer follows the user's VoiceOver voice and rate settings where they apply.
        utterance.prefersAssistiveTechnologySettings = true
        // The article's language when the device has a voice for it; otherwise the system default voice.
        if let code = script.languageCode {
            utterance.voice = AVSpeechSynthesisVoice(language: code)
        }
        // A short breath between paragraphs.
        utterance.postUtteranceDelay = 0.25
        let synthesizer = ensureSynthesizer()
        claimAudio()
        currentUtterance = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        segmentStartOffset = remainder.startOffset
        spokenOffset = segmentStartOffset
        currentUtterance = ObjectIdentifier(utterance)
        recentUtterances = Array((recentUtterances + [utterance]).suffix(4))
        synthesizer.speak(utterance)
    }

    private func stopSynthesizer() {
        currentUtterance = nil
        synthesizer?.stopSpeaking(at: .immediate)
    }

    private func ensureSynthesizer() -> AVSpeechSynthesizer {
        if let synthesizer { return synthesizer }
        let synthesizer = AVSpeechSynthesizer()
        #if os(iOS)
        // Uses the app's audio session (set by MediaAudioSession), so it shares the rules with video.
        synthesizer.usesApplicationAudioSession = true
        #endif
        let delegate = SpeechDelegate { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        synthesizer.delegate = delegate
        self.synthesizer = synthesizer
        self.delegate = delegate
        #if os(iOS)
        observeAudioSession()
        #endif
        return synthesizer
    }

    private func handle(_ event: SpeechDelegate.Event) {
        switch event {
        case let .willSpeak(utterance, location):
            guard utterance == currentUtterance else { return }
            spokenOffset = segmentStartOffset + location
        case let .finished(utterance):
            guard utterance == currentUtterance else { return }
            currentUtterance = nil
            apply(queue.segmentFinished())
        }
    }

    // MARK: Audio session, Now Playing, remote commands (iOS)

    private func claimAudio() {
        #if os(iOS)
        if !holdsAudioSession {
            MediaAudioSession.beginSpeech()
            holdsAudioSession = true
        }
        guard !ownsSound else { return }
        // Tell a playing video to pause: only one thing speaks at a time. Once per start or resume, not per paragraph.
        MediaAudioSession.announce(.speech)
        ownsSound = true
        // The Lock Screen controls are Listen's again (the caller then updates Now Playing).
        registerRemoteCommands()
        #endif
    }

    #if os(iOS)
    /// A video took the sound (and may be in Picture in Picture): the Lock Screen and the headphone buttons belong to
    /// it, so Listen's Now Playing entry and command targets go until Listen is resumed.
    private func yieldSystemControls() {
        unregisterRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    #endif

    private func releaseAudio() {
        #if os(iOS)
        guard holdsAudioSession else { return }
        holdsAudioSession = false
        ownsSound = false
        unregisterRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MediaAudioSession.end()
        #endif
    }

    private func updateNowPlaying() {
        #if os(iOS)
        guard holdsAudioSession, ownsSound, let script, queue.isActive else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = ListenNowPlaying.info(
            title: script.displayTitle,
            source: script.sourceTitle,
            position: position.current,
            count: position.total,
            isPlaying: isPlaying,
            speed: speed
        )
        #endif
    }

    #if os(iOS)
    private func registerRemoteCommands() {
        guard remoteTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (ListenController) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                // Handled on the main actor; the targets exist only while an article is being read.
                Task { @MainActor in
                    guard let self, self.script != nil else { return }
                    action(self)
                }
                return .success
            }
            remoteTargets.append((command, target))
        }
        add(center.playCommand) { $0.play() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        add(center.nextTrackCommand) { $0.skipForward() }
        add(center.previousTrackCommand) { $0.skipBack() }
    }

    private func unregisterRemoteCommands() {
        for (command, target) in remoteTargets {
            command.removeTarget(target)
        }
        remoteTargets.removeAll()
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        // A video the user started takes the sound: pause reading (it resumes only when the user asks).
        observers.append(center.addObserver(forName: MediaAudioSession.ownerDidChange, object: nil, queue: .main) { [weak self] note in
            let owner = note.userInfo?[MediaAudioSession.ownerKey] as? String
            MainActor.assumeIsolated {
                guard owner == MediaAudioSession.Owner.video.rawValue, let self, self.holdsAudioSession else { return }
                let hadSound = self.ownsSound
                self.ownsSound = false
                self.pauseNow()
                if hadSound { self.yieldSystemControls() }
            }
        })
        // A call or Siri interrupts: the synthesizer pauses too, so the state matches what is heard; nothing
        // restarts on its own afterwards.
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated {
                guard began, let self else { return }
                self.pauseNow()
            }
        })
        // Headphones unplugged (or a Bluetooth route gone): pause rather than read aloud through the speaker. The
        // user resumes.
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                guard reason == .oldDeviceUnavailable, let self else { return }
                self.pauseNow()
            }
        })
    }
    #endif
}

#if os(iOS)
/// The Lock Screen / Control Center description of what Listen is reading.
enum ListenNowPlaying {
    static func info(title: String, source: String, position: Int, count: Int, isPlaying: Bool, speed: Double) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: source,
            MPMediaItemPropertyMediaType: MPMediaType.anyAudio.rawValue,
            MPNowPlayingInfoPropertyChapterNumber: max(position - 1, 0),
            MPNowPlayingInfoPropertyChapterCount: count,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
    }
}
#endif

/// Forwards synthesizer callbacks (which may arrive on any thread) as plain values; the controller hops to the
/// main actor and ignores callbacks for utterances it already stopped.
private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, Sendable {
    enum Event: Sendable {
        case willSpeak(ObjectIdentifier, location: Int)
        case finished(ObjectIdentifier)
    }

    private let send: @Sendable (Event) -> Void

    init(send: @escaping @Sendable (Event) -> Void) {
        self.send = send
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        // UTF-16 units, kept as they are: converting to characters here would walk the string on every word.
        send(.willSpeak(ObjectIdentifier(utterance), location: characterRange.location))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        send(.finished(ObjectIdentifier(utterance)))
    }
}
