import GwydionCore
import GwydionDesignSystem
import GwydionNetworking
import SwiftUI

/// A feed image loaded through the SSRF-safe `ImagePipeline` (ADR-0003), never through `AsyncImage`.
///
/// - Draws a memory-cached image on its first frame, so scrolling back never flashes a placeholder.
/// - Honours "Load images" (off: cache only, no host is contacted) and Low Data Mode (the pipeline refuses
///   constrained paths unless the user taps to load this one image).
/// - Reserves the image's declared aspect ratio while loading, so cards do not jump.
/// - Uses the attachment's alt text as the VoiceOver label; images without alt text are decorative.
struct RemoteImage: View {
    let attachment: Attachment
    /// Longest edge in points; the pipeline downsamples to this times the display scale.
    let maxPointSize: CGFloat
    var contentMode: ContentMode = .fill
    /// Prefer the provider's preview (rows, cards) or the full image (reader).
    var usesPreview = true

    @Environment(\.gwydionImages) private var images
    @Environment(\.gwydionImagePolicy) private var policy
    @Environment(\.displayScale) private var displayScale
    @State private var image: DecodedImage?
    @State private var blocked = false
    @State private var oneOffPolicy: ImageNetworkPolicy?

    private var request: ImageRequest {
        ImageRequest(
            url: usesPreview ? attachment.thumbnailSourceURL : attachment.mediaURL,
            maxPixelSize: max(64, Int((maxPointSize * displayScale).rounded(.up)))
        )
    }

    var body: some View {
        ZStack {
            Rectangle().fill(GwydionColor.raised.opacity(0.6))
            if let shown = image ?? images?.cachedImage(for: request) {
                Image(decorative: shown.cgImage, scale: displayScale)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else if blocked {
                Button {
                    oneOffPolicy = .unrestricted
                } label: {
                    Label(LocalizedStringResource("Load image", bundle: .module), systemImage: "photo")
                        .font(.footnote)
                }
                .gwydionSecondaryButton()
            } else {
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(GwydionColor.muted.opacity(0.6))
                    .accessibilityHidden(true)
            }
        }
        .clipped()
        .accessibilityElement(children: image == nil && blocked ? .contain : .ignore)
        .modifier(AltText(text: attachment.altText, hasImage: image != nil))
        .task(id: TaskKey(url: request.url, size: request.maxPixelSize, policy: oneOffPolicy ?? policy)) {
            await load()
        }
    }

    private func load() async {
        guard let images else { return }
        if let cached = images.cachedImage(for: request) {
            image = cached
            return
        }
        do {
            let loaded = try await images.image(for: request, network: oneOffPolicy ?? policy)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            blocked = false
        } catch is CancellationError {
            return
        } catch {
            // Not cached with "Load images" off, or refused by Low Data Mode: offer a one-off load.
            blocked = (oneOffPolicy ?? policy) != .unrestricted
        }
    }

    private struct TaskKey: Hashable {
        let url: URL
        let size: Int
        let policy: ImageNetworkPolicy
    }
}

/// VoiceOver: the image's alt text, or hidden when it has none (decorative).
private struct AltText: ViewModifier {
    let text: String?
    let hasImage: Bool

    func body(content: Content) -> some View {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityAddTraits(.isImage)
        } else if hasImage {
            content.accessibilityHidden(true)
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// The app's image pipeline; `nil` in previews and tests that do not need images.
    @Entry var gwydionImages: ImagePipeline?
    /// `.respectsLowDataMode` when "Load images" is on, `.cacheOnly` when it is off.
    @Entry var gwydionImagePolicy: ImageNetworkPolicy = .respectsLowDataMode
}
