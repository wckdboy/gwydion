import CoreGraphics
import Foundation
import Testing
@testable import GwydionFeatures
import GwydionCore

// Review of PR #46: immersive layout and navigation rules, and the provider gate on media playback.

private func media(_ kind: AttachmentKind, width: Int? = nil, height: Int? = nil) -> GwydionCore.Attachment {
    GwydionCore.Attachment(id: "a", itemID: "i", mediaURL: URL(string: "https://cdn.example/a")!, kind: kind, width: width, height: height)
}

@Suite("Immersive layout")
struct ImmersiveLayoutTests {
    @Test("Portrait, square and undeclared images and videos fill the page; wider media and audio fit")
    func fillsPage() {
        #expect(ImmersiveLayout.fillsPage(media(.image)))
        #expect(ImmersiveLayout.fillsPage(media(.video)))
        #expect(ImmersiveLayout.fillsPage(media(.image, width: 9, height: 16)))
        #expect(ImmersiveLayout.fillsPage(media(.video, width: 1080, height: 1080)))
        #expect(ImmersiveLayout.fillsPage(media(.image, width: 5, height: 4)), "1.25 still fills")
        #expect(!ImmersiveLayout.fillsPage(media(.image, width: 4, height: 3)))
        #expect(!ImmersiveLayout.fillsPage(media(.video, width: 16, height: 9)))
        #expect(!ImmersiveLayout.fillsPage(media(.audio)))
    }

    @Test("Decode size follows the area the media occupies and never exceeds 4096 px")
    func decodeSize() {
        let page = CGSize(width: 400, height: 800)
        // A 16:9 image fitted on a portrait page is as wide as the page.
        #expect(ImmersiveLayout.decodePointSize(for: media(.image, width: 1600, height: 900), in: page, fills: false, scale: 3) == 400)
        // A 9:16 image filling a 1:2 page: height matches (800), width overflows to 450.
        #expect(ImmersiveLayout.decodePointSize(for: media(.image, width: 900, height: 1600), in: page, fills: true, scale: 3) == 800)
        // A square image filling a 1:2 page is 800 × 800.
        #expect(ImmersiveLayout.decodePointSize(for: media(.image, width: 10, height: 10), in: page, fills: true, scale: 2) == 800)
        // Undeclared: the page's long edge.
        #expect(ImmersiveLayout.decodePointSize(for: media(.image), in: page, fills: true, scale: 2) == 800)
        // A very tall image filling a wide page would need 1024 × 8 pt; capped at 4096 px / 3.
        let capped = ImmersiveLayout.decodePointSize(for: media(.image, width: 1, height: 8), in: CGSize(width: 1024, height: 768), fills: true, scale: 3)
        #expect(abs(capped - 4096.0 / 3) < 0.001)
        #expect(ImmersiveLayout.cappedPointSize(2732, scale: 2) == 2048)
        #expect(ImmersiveLayout.cappedPointSize(500, scale: 2) == 500)
    }
}

@Suite("Immersive navigation")
struct ImmersiveNavigationTests {
    @Test("First unread skips handled entries and entries whose item is gone")
    func firstUnread() {
        let pages = ["a", "b", "c", "d"]
        let states: [String: EditionEntryState] = ["a": .read, "c": .unread, "d": .unread] // "b" was deleted
        let state: (String) -> EditionEntryState? = { states[$0] }
        #expect(ImmersiveNavigation.firstUnread(after: nil, in: pages, state: state) == "c")
        #expect(ImmersiveNavigation.firstUnread(after: "c", in: pages, state: state) == "d")
        #expect(ImmersiveNavigation.firstUnread(after: "d", in: pages, state: state) == nil)
        #expect(ImmersiveNavigation.firstUnread(after: nil, in: ["b"], state: state) == nil, "a missing entry is never unread")
    }
}

@Suite("Media playback gate")
struct MediaPlaybackGateTests {
    @Test("Video hosts of switched-off providers are refused with the provider's reason; Reddit media always")
    func providerGate() throws {
        let off = MediaPlaybackContext(availability: ProviderAvailability(youTubeEnabled: false))
        let reason = try #require(off.refusal(for: URL(string: "https://rr1.googlevideo.com/v.mp4")!))
        #expect(reason == ProviderAvailability(youTubeEnabled: false).unavailableReason(.youtube))
        #expect(off.refusal(for: URL(string: "https://v.redd.it/abc/HLSPlaylist.m3u8")!) != nil)
        #expect(off.refusal(for: URL(string: "https://cdn.example/clip.mp4")!) == nil)
        let on = MediaPlaybackContext(availability: ProviderAvailability(youTubeEnabled: true))
        #expect(on.refusal(for: URL(string: "https://rr1.googlevideo.com/v.mp4")!) == nil)
        #expect(on != off, "a Settings change re-renders media views")
    }
}
