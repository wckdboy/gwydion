import AVFoundation
import AVKit
import GwydionCore
import GwydionDesignSystem
import GwydionNetworking
import SwiftUI

// Issue #44: video posters, tap-to-play video and audio, and the full-screen image viewer.

/// A video's poster from the image pipeline (or a quiet placeholder without one), with a play glyph and the
/// declared duration. Purely visual: rows and cards open the reader, the reader and immersive pages add the tap.
struct VideoPoster: View {
    let attachment: Attachment
    var maxPointSize: CGFloat = GwydionSpacing.readableWidth
    var contentMode: ContentMode = .fill
    var placeholderRatio: CGFloat? = 16.0 / 9.0
    var glyphSize: GlyphSize = .regular
    /// The stream is being checked after a tap: a spinner replaces the play glyph.
    var isChecking = false

    enum GlyphSize { case small, regular, large }

    var body: some View {
        ZStack {
            if let poster = attachment.posterImage {
                RemoteImage(
                    attachment: poster,
                    maxPointSize: maxPointSize,
                    contentMode: contentMode,
                    usesPreview: false,
                    placeholderRatio: placeholderRatio
                )
            } else {
                Rectangle()
                    .fill(LinearGradient(colors: [GwydionColor.raised, GwydionColor.canvas], startPoint: .top, endPoint: .bottom))
                    .aspectRatio(placeholderRatio, contentMode: .fit)
            }
        }
        .overlay {
            if isChecking {
                ProgressView()
                    .controlSize(glyphSize == .large ? .large : .regular)
                    .tint(.white)
                    .padding(GwydionSpacing.m)
                    .background(.black.opacity(0.55), in: Circle())
            } else {
                PlayGlyph(size: glyphSize, systemImage: attachment.kind == .audio ? "waveform" : "play.fill")
            }
        }
        // On immersive pages (large glyph) the trailing edge belongs to the action rail, so the duration moves left.
        .overlay(alignment: glyphSize == .large ? .bottomLeading : .bottomTrailing) {
            if let duration = attachment.formattedDuration, glyphSize != .small {
                Text(verbatim: duration)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, GwydionSpacing.xs)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(GwydionSpacing.xs)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(for: attachment))
        .accessibilityAddTraits(.isImage)
    }

    /// "Video, 1:28. A boat at dusk": kind, duration and alt text.
    static func label(for attachment: Attachment) -> Text {
        var parts = [attachment.kind == .audio ? String(localized: "Audio", bundle: .module) : String(localized: "Video", bundle: .module)]
        if let duration = attachment.formattedDuration { parts.append(duration) }
        if let alt = attachment.altText, !alt.isEmpty { parts.append(alt) }
        return Text(verbatim: parts.joined(separator: ", "))
    }
}

/// The round play glyph over posters: a dark disc so it reads on light and dark images alike.
struct PlayGlyph: View {
    var size: VideoPoster.GlyphSize = .regular
    var systemImage = "play.fill"

    var body: some View {
        let diameter: CGFloat = switch size {
        case .small: 26
        case .regular: 52
        case .large: 72
        }
        Image(systemName: systemImage)
            .font(.system(size: diameter * 0.38, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(.black.opacity(0.55), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Video or audio that plays only when tapped (issue #44). States: poster → (tap) → checking → player, or a calm
/// panel when Settings, cellular or Low Data Mode hold it back ("Play anyway"), when the stream is unsafe or switched
/// off ("Open original"), or when it could not be checked ("Try again"). Stops when `isActive` turns false or the view
/// leaves the screen; never starts anything else afterwards. A GIF-style clip (`Attachment.loops`) loops muted without
/// the full controls once tapped; tapping it again pauses.
struct PlayableMedia: View {
    let attachment: Attachment
    var maxPointSize: CGFloat = GwydionSpacing.readableWidth
    /// Fill a full-screen page (immersive) instead of sizing to the declared ratio (reader).
    var fillsContainer = false
    /// With `fillsContainer`: crop the poster and the picture to fill the page (portrait media) instead of fitting.
    var cropsToFill = false
    var isActive = true
    /// The post or article the media belongs to, offered when it cannot be played here.
    var originalURL: URL?

    @Environment(\.gwydionMediaPlayback) private var context
    @Environment(\.gwydionMediaPreflight) private var preflight
    @Environment(\.openURL) private var openURL
    @State private var phase: Phase = .poster
    @State private var prepared: PreparedPlayer?
    @State private var checking: Task<Void, Never>?
    @State private var paused = false
    /// Width of the immersive action rail plus its margin, kept free on both sides so the notice stays centred.
    static let railClearance: CGFloat = 64

    /// Whether the last tap was "Play anyway", so "Try again" keeps the same network permissions.
    @State private var override = false

    private enum Phase: Equatable {
        case poster
        case checking
        case playing
        case blocked(MediaBlockReason)
        case unavailable
        case refused(String)
        case failed(String)
    }

    private var isAudio: Bool { attachment.kind == .audio }

    private var ratio: CGFloat {
        if isAudio { return 3 }
        return CGFloat(min(max(attachment.aspectRatio ?? 16.0 / 9.0, 0.5), 2.4))
    }

    /// Fitted media keeps its ratio (centred on an immersive page); cropped media takes the whole container.
    private var shapeRatio: CGFloat? { fillsContainer && cropsToFill ? nil : ratio }

    /// Open original: the post, or the media itself when it has a web address.
    private var openTarget: URL? {
        if let originalURL { return originalURL }
        let scheme = attachment.mediaURL.scheme?.lowercased()
        return scheme == "https" || scheme == "http" ? attachment.mediaURL : nil
    }

    var body: some View {
        content
            .onChange(of: isActive) { _, active in if !active { stop() } }
            .onDisappear { stop() }
            #if os(iOS)
            // Listen started reading (issue #54): pause this video so the two never talk over each other.
            .onReceive(NotificationCenter.default.publisher(for: MediaAudioSession.ownerDidChange)) { note in
                guard note.userInfo?[MediaAudioSession.ownerKey] as? String == MediaAudioSession.Owner.speech.rawValue,
                      let prepared, !attachment.loops, prepared.player.rate != 0 else { return }
                prepared.player.pause()
            }
            // Resumed from the system player's own controls: tell Listen to pause.
            .onReceive(NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification)) { note in
                guard let prepared, !attachment.loops, (note.object as? AVPlayer) === prepared.player,
                      prepared.player.rate != 0 else { return }
                MediaAudioSession.announce(.video)
            }
            #endif
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .poster, .checking:
            Button(action: { play(userOverride: false) }) {
                VideoPoster(
                    attachment: attachment,
                    maxPointSize: maxPointSize,
                    contentMode: cropsToFill && fillsContainer ? .fill : .fit,
                    placeholderRatio: shapeRatio,
                    glyphSize: fillsContainer ? .large : .regular,
                    isChecking: phase == .checking
                )
                .frame(maxWidth: .infinity, maxHeight: fillsContainer ? .infinity : nil)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(phase == .checking)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(VideoPoster.label(for: attachment))
            .accessibilityValue(phase == .checking ? Text("Checking", bundle: .module) : Text(verbatim: ""))
            .accessibilityHint(isAudio ? Text("Plays the audio", bundle: .module) : Text("Plays the video", bundle: .module))
            .accessibilityAddTraits(.startsMediaSession)
            .accessibilityIdentifier("media-play")
        case .playing:
            if let prepared {
                playing(prepared)
            }
        case let .blocked(reason):
            notice(
                title: isAudio ? Text("Audio not loaded", bundle: .module) : Text("Video not loaded", bundle: .module),
                message: reason.explanation
            ) {
                Button { play(userOverride: true) } label: {
                    Label(LocalizedStringResource("Play anyway", bundle: .module), systemImage: "play.fill")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .accessibilityIdentifier("media-play-anyway")
            }
            .accessibilityIdentifier("media-blocked")
        case .unavailable:
            notice(
                title: Text("This media can’t be played here", bundle: .module),
                message: Text("It is not offered over a secure connection from a public server. Open the original to watch or listen.", bundle: .module)
            ) { openOriginalButton }
            .accessibilityIdentifier("media-unavailable")
        case let .refused(reason):
            notice(
                title: isAudio
                    ? Text("This audio can’t be played safely. Open the original.", bundle: .module)
                    : Text("This video can’t be played safely. Open the original.", bundle: .module),
                message: Text(verbatim: reason)
            ) { openOriginalButton }
            .accessibilityIdentifier("media-refused")
        case let .failed(detail):
            notice(
                title: isAudio ? Text("The audio couldn’t be loaded", bundle: .module) : Text("The video couldn’t be loaded", bundle: .module),
                message: Text(verbatim: detail)
            ) {
                Button { play(userOverride: override) } label: {
                    Label(LocalizedStringResource("Try again", bundle: .module), systemImage: "arrow.clockwise")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .accessibilityIdentifier("media-retry")
                openOriginalButton
            }
            .accessibilityIdentifier("media-failed")
        }
    }

    @ViewBuilder
    private func playing(_ prepared: PreparedPlayer) -> some View {
        let surface = PlayerSurface(
            prepared: prepared,
            showsControls: !attachment.loops,
            fills: fillsContainer && cropsToFill
        )
        .aspectRatio(shapeRatio, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: fillsContainer ? .infinity : nil)
        if attachment.loops {
            // A looping clip has no controls: tapping pauses and resumes it.
            surface
                .contentShape(Rectangle())
                .onTapGesture { togglePause(prepared) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(VideoPoster.label(for: attachment))
                .accessibilityValue(paused ? Text("Paused", bundle: .module) : Text("Playing", bundle: .module))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { togglePause(prepared) }
                .accessibilityIdentifier("media-loop")
        } else {
            // No accessibility modifiers here: the system player exposes its own controls to VoiceOver.
            surface
        }
    }

    @ViewBuilder
    private var openOriginalButton: some View {
        if let openTarget {
            Button { openURL(openTarget) } label: {
                Label(LocalizedStringResource("Open original", bundle: .module), systemImage: "safari")
                    .frame(minHeight: GwydionSpacing.touchTarget)
            }
            .gwydionSecondaryButton()
            .accessibilityIdentifier("media-open-original")
        }
    }

    private func notice(title: Text, message: Text, @ViewBuilder actions: () -> some View) -> some View {
        ZStack {
            VideoPoster(
                attachment: attachment,
                maxPointSize: maxPointSize,
                contentMode: .fill,
                placeholderRatio: fillsContainer ? nil : ratio,
                glyphSize: .small
            )
            .blur(radius: 18)
            .overlay(Color.black.opacity(0.55))
            .accessibilityHidden(true)
            VStack(spacing: GwydionSpacing.s) {
                title
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                message
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: GwydionSpacing.s) { actions() }
                    VStack(spacing: GwydionSpacing.s) { actions() }
                }
            }
            .foregroundStyle(.white)
            .padding(GwydionSpacing.m)
            .frame(maxWidth: 420)
            // On an immersive page the trailing action rail overlaps the media; keep the message clear of it.
            .padding(.horizontal, fillsContainer ? Self.railClearance : 0)
            .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: .infinity, maxHeight: fillsContainer ? .infinity : nil)
        .clipShape(RoundedRectangle(cornerRadius: fillsContainer ? 0 : 16, style: .continuous))
    }

    private func play(userOverride: Bool) {
        override = userOverride
        let url = attachment.mediaURL
        switch context.decide(for: url, userOverride: userOverride) {
        case let .play(expensive, constrained):
            if let reason = context.refusal(for: url) {
                phase = .refused(reason)
                return
            }
            phase = .checking
            let availability = context.availability
            let preflight = preflight
            let mimeType = attachment.mimeType
            checking?.cancel()
            checking = Task {
                do {
                    let finalURL = try await preflight.check(
                        url,
                        mimeType: mimeType,
                        networkAccess: NetworkAccessPolicy(allowsConstrainedNetworkAccess: constrained, allowsExpensiveNetworkAccess: expensive),
                        refusesDestination: { availability.refusal(for: $0) }
                    )
                    guard !Task.isCancelled, phase == .checking, isActive else { return }
                    start(finalURL, expensive: expensive, constrained: constrained)
                } catch let MediaPreflightError.refused(reason) {
                    guard !Task.isCancelled else { return }
                    phase = .refused(reason)
                } catch let MediaPreflightError.failed(detail) {
                    guard !Task.isCancelled else { return }
                    phase = .failed(detail)
                } catch {
                    guard !Task.isCancelled else { return }
                    phase = .poster
                }
            }
        case let .blocked(reason):
            phase = .blocked(reason)
        case .unavailable:
            phase = .unavailable
        }
    }

    private func start(_ url: URL, expensive: Bool, constrained: Bool) {
        guard let prepared = MediaPlayerFactory.player(for: url, allowsExpensive: expensive, allowsConstrained: constrained, loops: attachment.loops) else {
            phase = .unavailable
            return
        }
        #if os(iOS)
        MediaAudioSession.begin(silent: attachment.loops)
        #endif
        self.prepared = prepared
        paused = false
        phase = .playing
        prepared.player.play()
    }

    private func togglePause(_ prepared: PreparedPlayer) {
        if paused {
            #if os(iOS)
            if !attachment.loops { MediaAudioSession.announce(.video) }
            #endif
            prepared.player.play()
        } else {
            prepared.player.pause()
        }
        paused.toggle()
    }

    private func stop() {
        checking?.cancel()
        checking = nil
        if let prepared {
            #if os(iOS)
            if prepared.isInPictureInPicture {
                // Playing in Picture in Picture: it keeps going without this view and ends when PiP closes.
                PictureInPictureKeeper.keep(prepared)
            } else {
                prepared.stop()
                MediaAudioSession.end()
            }
            #else
            prepared.stop()
            #endif
        }
        prepared = nil
        if phase == .playing || phase == .checking { phase = .poster }
    }
}

/// The system player: `AVPlayerViewController` on iOS (native controls, full screen, captions, Picture in Picture
/// for videos with controls; issue #50), `VideoPlayer` on the Mac.
private struct PlayerSurface: View {
    let prepared: PreparedPlayer
    var player: AVPlayer { prepared.player }
    var showsControls = true
    /// Crop to fill (portrait media on an immersive page) instead of fitting.
    var fills = false

    var body: some View {
        #if os(iOS)
        PlayerController(prepared: prepared, showsControls: showsControls, gravity: fills ? .resizeAspectFill : .resizeAspect)
            .background(fills ? Color.clear : Color.black)
        #else
        VideoPlayer(player: player)
        #endif
    }
}

#if os(iOS)
private struct PlayerController: UIViewControllerRepresentable {
    let prepared: PreparedPlayer
    let showsControls: Bool
    let gravity: AVLayerVideoGravity
    private var player: AVPlayer { prepared.player }

    func makeCoordinator() -> Coordinator { Coordinator(prepared: prepared) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = context.coordinator
        // Picture in Picture for videos with controls (not muted looping clips); started by the user, or by the
        // system when the user leaves the app while the tapped video plays.
        controller.allowsPictureInPicturePlayback = showsControls
        controller.canStartPictureInPictureAutomaticallyFromInline = showsControls
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = true
        controller.updatesNowPlayingInfoCenter = false
        controller.showsPlaybackControls = showsControls
        controller.videoGravity = gravity
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.prepared = prepared
        if controller.player !== player { controller.player = player }
        if controller.allowsPictureInPicturePlayback != showsControls {
            controller.allowsPictureInPicturePlayback = showsControls
            controller.canStartPictureInPictureAutomaticallyFromInline = showsControls
        }
        if controller.showsPlaybackControls != showsControls { controller.showsPlaybackControls = showsControls }
        if controller.videoGravity != gravity { controller.videoGravity = gravity }
    }

    /// Tracks Picture in Picture so the inline view's teardown does not stop a player that is still showing in PiP.
    @MainActor
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var prepared: PreparedPlayer

        init(prepared: PreparedPlayer) {
            self.prepared = prepared
        }

        nonisolated func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            MainActor.assumeIsolated { prepared.isInPictureInPicture = true }
        }

        nonisolated func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            MainActor.assumeIsolated { PictureInPictureKeeper.pictureInPictureEnded(prepared) }
        }

        nonisolated func playerViewController(
            _ controller: AVPlayerViewController,
            failedToStartPictureInPictureWithError error: any Error
        ) {
            MainActor.assumeIsolated { PictureInPictureKeeper.pictureInPictureEnded(prepared) }
        }

        /// The inline view may be gone (paged on, sheet closed); returning to the app then simply ends PiP.
        nonisolated func playerViewController(
            _ controller: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            completionHandler(true)
        }
    }
}
#endif

// MARK: - Image viewer

/// Which image of which gallery the full-screen viewer shows.
struct MediaViewerRequest: Identifiable, Equatable {
    let images: [Attachment]
    var index: Int
    var id: String { (images.first?.itemID ?? "") + "#\(index)" }
}

extension View {
    /// Presents the full-screen image viewer while `request` is set.
    @ViewBuilder
    func mediaViewer(_ request: Binding<MediaViewerRequest?>) -> some View {
        #if os(iOS)
        fullScreenCover(item: request) { MediaViewer(request: $0) }
        #else
        sheet(item: request) { MediaViewer(request: $0).frame(minWidth: 640, minHeight: 480) }
        #endif
    }
}

/// Full-screen images: pinch or double-tap to zoom, drag to pan when zoomed, swipe sideways through the
/// gallery, swipe down (or Close, or Escape) to dismiss. Alt text is shown under each image.
struct MediaViewer: View {
    let request: MediaViewerRequest
    @State private var index: Int
    @State private var dismissOffset: CGFloat = 0
    @State private var zoomed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(request: MediaViewerRequest) {
        self.request = request
        _index = State(initialValue: min(max(request.index, 0), max(request.images.count - 1, 0)))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(abs(dismissOffset) / 600, 0.6)).ignoresSafeArea()
            gallery
                .offset(y: dismissOffset)
            chrome
        }
        .environment(\.colorScheme, .dark)
        .simultaneousGesture(zoomed ? nil : dismissDrag)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { dismiss() }
        .accessibilityIdentifier("media-viewer")
    }

    @ViewBuilder
    private var gallery: some View {
        #if os(iOS)
        TabView(selection: $index) {
            ForEach(Array(request.images.enumerated()), id: \.offset) { offset, image in
                ZoomableImage(attachment: image, zoomed: offset == index ? $zoomed : .constant(false))
                    .tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        #else
        if request.images.indices.contains(index) {
            ZoomableImage(attachment: request.images[index], zoomed: $zoomed)
        }
        #endif
    }

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Label(LocalizedStringResource("Close", bundle: .module), systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
                }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("media-viewer-close")
                Spacer()
                if request.images.count > 1 {
                    Text("\(index + 1) of \(request.images.count)", bundle: .module)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, GwydionSpacing.s)
                        .padding(.vertical, GwydionSpacing.xs)
                        .glassEffect(.regular, in: Capsule())
                }
            }
            .padding(.horizontal, GwydionSpacing.m)
            .padding(.top, GwydionSpacing.xs)
            Spacer()
            #if !os(iOS)
            if request.images.count > 1 {
                HStack {
                    Button { index = max(index - 1, 0) } label: {
                        Label(LocalizedStringResource("Previous image", bundle: .module), systemImage: "chevron.backward")
                    }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(index == 0)
                    Button { index = min(index + 1, request.images.count - 1) } label: {
                        Label(LocalizedStringResource("Next image", bundle: .module), systemImage: "chevron.forward")
                    }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index >= request.images.count - 1)
                }
                .buttonStyle(.glass)
            }
            #endif
            if request.images.indices.contains(index), let alt = request.images[index].altText, !alt.isEmpty {
                Text(verbatim: alt)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: GwydionSpacing.readableWidth, alignment: .leading)
                    .padding(GwydionSpacing.s)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(GwydionSpacing.m)
                    .accessibilityHidden(true) // The image itself carries the alt text for VoiceOver.
                    .accessibilityIdentifier("media-viewer-alt")
            }
        }
        .opacity(dismissOffset == 0 ? 1 : 0.4)
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                // Only a mostly vertical, downward drag; sideways drags page the gallery.
                guard value.translation.height > 0, abs(value.translation.height) > abs(value.translation.width) else { return }
                dismissOffset = value.translation.height
            }
            .onEnded { value in
                if dismissOffset > 140 || value.predictedEndTranslation.height > 400 {
                    dismiss()
                } else if reduceMotion {
                    dismissOffset = 0
                } else {
                    withAnimation(.snappy) { dismissOffset = 0 }
                }
            }
    }
}

/// One image in the viewer: fits the screen, pinch or double-tap zooms (1×–5×), drag pans when zoomed.
private struct ZoomableImage: View {
    let attachment: Attachment
    @Binding var zoomed: Bool
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            RemoteImage(
                attachment: attachment,
                // Twice the screen for zooming, but never more than 4096 px on the long edge (memory).
                maxPointSize: ImmersiveLayout.cappedPointSize(max(proxy.size.width, proxy.size.height) * 2, scale: displayScale),
                contentMode: .fit,
                usesPreview: false,
                offersOneOffLoad: true,
                placeholderRatio: attachment.aspectRatio.map { CGFloat($0) },
                adoptsImageRatio: true
            )
            .scaleEffect(scale)
            .offset(offset)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(magnify)
            .simultaneousGesture(scale > 1 ? pan : nil)
            .onTapGesture(count: 2) { toggleZoom() }
            .accessibilityZoomAction { action in
                switch action.direction {
                case .zoomIn: setScale(min(scale * 2, 5))
                case .zoomOut: setScale(max(scale / 2, 1))
                }
            }
        }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(lastScale * value.magnification, 1), 5)
                zoomed = scale > 1.01
            }
            .onEnded { _ in setScale(scale) }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(width: lastOffset.width + value.translation.width, height: lastOffset.height + value.translation.height)
            }
            .onEnded { _ in lastOffset = offset }
    }

    private func toggleZoom() {
        setScale(scale > 1.01 ? 1 : 2.5)
    }

    private func setScale(_ value: CGFloat) {
        let update = {
            scale = value
            lastScale = value
            if value <= 1.01 {
                scale = 1
                lastScale = 1
                offset = .zero
                lastOffset = .zero
            }
            zoomed = scale > 1.01
        }
        if reduceMotion { update() } else { withAnimation(.snappy, update) }
    }
}
