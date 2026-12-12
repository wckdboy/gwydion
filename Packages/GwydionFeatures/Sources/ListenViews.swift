import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// The reader's Listen button (issue #54): starts reading the article aloud, or stops it when this article is the
/// one being read. Shown only once the text is visible (a content warning must be revealed first).
struct ListenButton: View {
    let listening: ListenController
    let script: ListenScript

    var body: some View {
        let active = listening.isListening(to: script.itemID)
        Button {
            if active { listening.stop() } else { listening.start(script) }
        } label: {
            Label(
                active ? LocalizedStringResource("Stop listening", bundle: .module) : LocalizedStringResource("Listen", bundle: .module),
                systemImage: active ? "stop.fill" : "headphones"
            )
            .frame(minHeight: GwydionSpacing.touchTarget)
        }
        .gwydionSecondaryButton()
        .accessibilityHint(active ? Text("Stops reading this article aloud.", bundle: .module) : Text("Reads this article aloud on this device.", bundle: .module))
        .accessibilityIdentifier("listen-button")
    }
}

/// The now-playing glass strip while Listen reads: title and paragraph position, paragraph back/forward,
/// play/pause, speed and stop. Every control is at least 44 pt and labelled for VoiceOver.
struct ListenStrip: View {
    let listening: ListenController
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let script = listening.script, listening.isActive {
            VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                HStack(alignment: .center, spacing: GwydionSpacing.xs) {
                    Image(systemName: "headphones")
                        .foregroundStyle(GwydionColor.muted)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: script.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(GwydionColor.ink)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        positionText
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(GwydionColor.muted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Listening to \(script.displayTitle)", bundle: .module))
                    .accessibilityValue(positionText)
                    .accessibilityIdentifier("listen-position")
                    Spacer(minLength: 0)
                    stopButton
                }
                controls
            }
            .padding(.horizontal, GwydionSpacing.s)
            .padding(.vertical, GwydionSpacing.xs)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .frame(maxWidth: GwydionSpacing.readableWidth)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("listen-strip")
        }
    }

    private var positionText: Text {
        let position = listening.position
        return listening.isPlaying
            ? Text("Part \(position.current) of \(position.total)", bundle: .module)
            : Text("Paused · part \(position.current) of \(position.total)", bundle: .module)
    }

    private var controls: some View {
        HStack(spacing: GwydionSpacing.xs) {
            speedMenu
            Spacer(minLength: 0)
            iconButton(LocalizedStringResource("Previous paragraph", bundle: .module), systemImage: "backward.end.fill", id: "listen-back") {
                listening.skipBack()
            }
            iconButton(
                listening.isPlaying ? LocalizedStringResource("Pause", bundle: .module) : LocalizedStringResource("Play", bundle: .module),
                systemImage: listening.isPlaying ? "pause.fill" : "play.fill",
                id: "listen-play-pause",
                prominent: true
            ) {
                listening.togglePlayPause()
            }
            iconButton(LocalizedStringResource("Next paragraph", bundle: .module), systemImage: "forward.end.fill", id: "listen-forward") {
                listening.skipForward()
            }
            Spacer(minLength: 0)
            // Balances the speed menu so the transport stays centred.
            Color.clear.frame(width: GwydionSpacing.touchTarget * 1.5, height: 1).accessibilityHidden(true)
        }
    }

    private var speedMenu: some View {
        Menu {
            Picker(selection: Binding(get: { listening.speed }, set: { listening.setSpeed($0) })) {
                ForEach(ListenSpeed.steps, id: \.self) { step in
                    Text(verbatim: ListenSpeed.label(step)).tag(step)
                }
            } label: {
                Text("Speed", bundle: .module)
            }
        } label: {
            Text(verbatim: ListenSpeed.label(listening.speed))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(GwydionColor.ink)
                .frame(minWidth: GwydionSpacing.touchTarget * 1.5, minHeight: GwydionSpacing.touchTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Speed", bundle: .module))
        .accessibilityValue(Text(verbatim: ListenSpeed.label(listening.speed)))
        .accessibilityIdentifier("listen-speed")
    }

    private var stopButton: some View {
        iconButton(LocalizedStringResource("Stop listening", bundle: .module), systemImage: "xmark", id: "listen-stop") {
            listening.stop()
        }
    }

    private func iconButton(
        _ title: LocalizedStringResource,
        systemImage: String,
        id: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(prominent ? .title3 : .body)
                .foregroundStyle(GwydionColor.ink)
                .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }
}

/// A one-line version for the iPhone tab bar's bottom accessory while no reader is open: play/pause, the title,
/// and stop. Tapping the title does nothing more; the reader holds the full controls.
struct ListenAccessory: View {
    let listening: ListenController

    var body: some View {
        if let script = listening.script, listening.isActive {
            HStack(spacing: GwydionSpacing.xs) {
                Button {
                    listening.togglePlayPause()
                } label: {
                    Image(systemName: listening.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(listening.isPlaying ? Text("Pause", bundle: .module) : Text("Play", bundle: .module))
                .accessibilityIdentifier("listen-accessory-play-pause")
                Text(verbatim: script.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityLabel(Text("Listening to \(script.displayTitle)", bundle: .module))
                Spacer(minLength: 0)
                Button {
                    listening.stop()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: GwydionSpacing.touchTarget, height: GwydionSpacing.touchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Stop listening", bundle: .module))
                .accessibilityIdentifier("listen-accessory-stop")
            }
            .foregroundStyle(GwydionColor.ink)
            .padding(.horizontal, GwydionSpacing.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("listen-accessory")
        }
    }
}
