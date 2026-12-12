import GwydionCore
import GwydionDesignSystem
import GwydionNetworking
import SwiftUI

/// A feed image loaded through the SSRF-safe `ImagePipeline` (ADR-0003), never through `AsyncImage`.
///
/// - Draws a memory-cached image on its first frame, so scrolling back never flashes a placeholder.
/// - Honours "Load images" (off: cache only, no host is contacted) and Low Data Mode (the pipeline refuses
///   constrained paths). Only where `offersOneOffLoad` is set (the reader) does a refused load offer a
///   "Load image" button; lists and cards just keep the placeholder.
/// - Reserves `placeholderRatio` while loading so layouts do not jump; with `adoptsImageRatio` the loaded
///   image then takes its own proportions (the reader never crops).
/// - Uses the attachment's alt text as the VoiceOver label; images without alt text are decorative.
struct RemoteImage: View {
    let attachment: Attachment
    /// Longest edge in points; the pipeline downsamples to this times the display scale.
    let maxPointSize: CGFloat
    var contentMode: ContentMode = .fill
    /// Prefer the provider's preview (rows, cards) or the full image (reader).
    var usesPreview = true
    var offersOneOffLoad = false
    var placeholderRatio: CGFloat?
    var adoptsImageRatio = false

    @Environment(\.gwydionImages) private var images
    @Environment(\.gwydionImagePolicy) private var policy
    @Environment(\.displayScale) private var displayScale
    /// The loaded image together with the request it answers, so a recycled view never shows another
    /// item's image while its own loads.
    @State private var loaded: Loaded?
    @State private var blocked = false
    /// The one image URL the user explicitly asked to load; a replacement image never inherits it.
    @State private var oneOffURL: URL?

    private struct Loaded: Equatable {
        let request: ImageRequest
        let image: DecodedImage
    }

    private var request: ImageRequest {
        ImageRequest(
            url: usesPreview ? attachment.thumbnailSourceURL : attachment.mediaURL,
            maxPixelSize: max(64, Int((maxPointSize * displayScale).rounded(.up)))
        )
    }

    private var shown: DecodedImage? {
        if let loaded, loaded.request == request { return loaded.image }
        return images?.cachedImage(for: request)
    }

    var body: some View {
        let shown = shown
        ZStack {
            Rectangle().fill(GwydionColor.raised.opacity(0.6))
            if let shown {
                Image(decorative: shown.cgImage, scale: displayScale)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else if blocked && offersOneOffLoad {
                Button {
                    oneOffURL = request.url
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
        .aspectRatio(ratio(for: shown), contentMode: .fit)
        .clipped()
        .accessibilityElement(children: shown == nil && blocked && offersOneOffLoad ? .contain : .ignore)
        .modifier(AltText(text: attachment.altText, hasImage: shown != nil))
        .task(id: TaskKey(request: request, policy: effectivePolicy)) {
            await load()
        }
    }

    private var effectivePolicy: ImageNetworkPolicy {
        oneOffURL == request.url ? .unrestricted : policy
    }

    private func ratio(for image: DecodedImage?) -> CGFloat? {
        if adoptsImageRatio, let image, image.pixelHeight > 0 {
            return CGFloat(image.pixelWidth) / CGFloat(image.pixelHeight)
        }
        return placeholderRatio
    }

    private func load() async {
        let request = request
        if loaded?.request != request {
            loaded = nil
            blocked = false
        }
        guard let images else { return }
        if let cached = images.cachedImage(for: request) {
            loaded = Loaded(request: request, image: cached)
            return
        }
        do {
            let image = try await images.image(for: request, network: effectivePolicy)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { loaded = Loaded(request: request, image: image) }
            blocked = false
        } catch {
            guard !Task.isCancelled else { return }
            // Only "not cached while images are off" and Low Data Mode refusals can be overridden by the
            // user; anything else (404, wrong type, too large, unsafe URL) keeps the placeholder.
            switch error {
            case ImageLoadingError.notCached, GwydionError.networkRestricted:
                blocked = effectivePolicy != .unrestricted
            default:
                blocked = false
            }
        }
    }

    private struct TaskKey: Hashable {
        let request: ImageRequest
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
