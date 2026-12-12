import AVFoundation
import AVKit
import GwydionCore
import GwydionDesignSystem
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
        .overlay { PlayGlyph(size: glyphSize, systemImage: attachment.kind == .audio ? "waveform" : "play.fill") }
        .overlay(alignment: .bottomTrailing) {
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

/// Video or audio that plays only when tapped (issue #44). States: poster → (tap) → player, or a calm
/// "Video not loaded" panel when Settings, cellular or Low Data Mode hold it back, with "Play anyway".
/// Stops when `isActive` turns false or the view leaves the screen; never starts anything else afterwards.
struct PlayableMedia: View {
    let attachment: Attachment
    var maxPointSize: CGFloat = GwydionSpacing.readableWidth
    /// Fit inside a full-screen page (immersive) instead of sizing to the declared ratio (reader).
    var fillsContainer = false
    var isActive = true

    @Environment(\.gwydionMediaPlayback) private var context
    @State private var phase: Phase = .poster
    @State private var player: AVPlayer?

    private enum Phase: Equatable {
        case poster
        case playing
        case blocked(MediaBlockReason)
        case unavailable
    }

    private var ratio: CGFloat {
        if attachment.kind == .audio { return 3 }
        return CGFloat(min(max(attachment.aspectRatio ?? 16.0 / 9.0, 0.5), 2.4))
    }

    var body: some View {
        content
            .onChange(of: isActive) { _, active in if !active { stop() } }
            .onDisappear { stop() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .poster:
            Button(action: { play(userOverride: false) }) {
                VideoPoster(
                    attachment: attachment,
                    maxPointSize: maxPointSize,
                    contentMode: .fit,
                    placeholderRatio: fillsContainer ? nil : ratio,
                    glyphSize: fillsContainer ? .large : .regular
                )
                .frame(maxWidth: .infinity, maxHeight: fillsContainer ? .infinity : nil)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(VideoPoster.label(for: attachment))
            .accessibilityHint(attachment.kind == .audio ? Text("Plays the audio", bundle: .module) : Text("Plays the video", bundle: .module))
            .accessibilityAddTraits(.startsMediaSession)
            .accessibilityIdentifier("media-play")
        case .playing:
            if let player {
                PlayerSurface(player: player, isAudio: attachment.kind == .audio)
                    .aspectRatio(fillsContainer ? nil : ratio, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: fillsContainer ? .infinity : nil)
                    .accessibilityLabel(VideoPoster.label(for: attachment))
            }
        case let .blocked(reason):
            notice(
                title: attachment.kind == .audio
                    ? Text("Audio not loaded — tap to play", bundle: .module)
                    : Text("Video not loaded — tap to play", bundle: .module),
                message: reason.explanation
            ) {
                Button { play(userOverride: true) } label: {
                    Label(LocalizedStringResource("Play anyway", bundle: .module), systemImage: "play.fill")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .accessibilityIdentifier("media-play-anyway")
            }
        case .unavailable:
            notice(
                title: Text("This media can’t be played here", bundle: .module),
                message: Text("It is not offered over a secure connection from a public server. Open the original to watch or listen.", bundle: .module)
            ) { EmptyView() }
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
                message
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                actions()
            }
            .foregroundStyle(.white)
            .padding(GwydionSpacing.m)
            .frame(maxWidth: 420)
            .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: .infinity, maxHeight: fillsContainer ? .infinity : nil)
        .clipShape(RoundedRectangle(cornerRadius: fillsContainer ? 0 : 16, style: .continuous))
        .accessibilityIdentifier("media-blocked")
    }

    private func play(userOverride: Bool) {
        switch context.decide(for: attachment.mediaURL, userOverride: userOverride) {
        case let .play(expensive, constrained):
            guard let player = MediaPlayerFactory.player(for: attachment.mediaURL, allowsExpensive: expensive, allowsConstrained: constrained) else {
                phase = .unavailable
                return
            }
            self.player = player
            phase = .playing
            player.play()
        case let .blocked(reason):
            phase = .blocked(reason)
        case .unavailable:
            phase = .unavailable
        }
    }

    private func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if phase == .playing { phase = .poster }
    }
}

/// The system player: `AVPlayerViewController` on iOS (native controls, full screen, captions), `VideoPlayer` on
/// the Mac. Picture in Picture stays off: it needs the background-audio capability, which the app does not declare.
private struct PlayerSurface: View {
    let player: AVPlayer
    let isAudio: Bool

    var body: some View {
        #if os(iOS)
        PlayerController(player: player)
            .background(Color.black)
        #else
        VideoPlayer(player: player)
        #endif
    }
}

#if os(iOS)
private struct PlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = false
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = true
        controller.updatesNowPlayingInfoCenter = false
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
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

    var body: some View {
        GeometryReader { proxy in
            RemoteImage(
                attachment: attachment,
                maxPointSize: max(proxy.size.width, proxy.size.height) * 2,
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
