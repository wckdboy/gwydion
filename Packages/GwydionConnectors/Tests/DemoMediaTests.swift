import Foundation
import ImageIO
import Testing
@testable import GwydionConnectors
import GwydionCore
import GwydionNetworking

@Suite("Demo media")
struct DemoMediaTests {
    @Test("Demo images are drawn locally at the declared size; other hosts go to the real client")
    func servesDemoImagesLocally() async throws {
        let fallback = StubHTTPClient { request in
            HTTPResponse(statusCode: 204, headers: [:], body: Data(), finalURL: request.url)
        }
        let client = DemoMediaHTTPClient(fallback: fallback)
        let demo = try await client.perform(HTTPRequest(url: URL(string: "https://demo.gwydion.invalid/media/sky-320x200.png")!))
        #expect(demo.headerValue(for: "Content-Type") == "image/png")
        let source = try #require(CGImageSourceCreateWithData(demo.body as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 320)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 200)
        #expect(fallback.requests.isEmpty, "demo media never reaches the network client")

        let other = try await client.perform(HTTPRequest(url: URL(string: "https://img.example.com/a.png")!))
        #expect(other.statusCode == 204 && fallback.requests.count == 1)

        await #expect(throws: GwydionError.self) {
            _ = try await client.perform(HTTPRequest(url: URL(string: "https://demo.gwydion.invalid/media/huge-90000x2.png")!))
        }
    }

    @Test("The demo edition has images (one item with two) and a poster-only video that never streams")
    func demoBundleMedia() throws {
        let items = DemoFeedFixtures.makeBundle().itemsBySourceID.values.flatMap { $0 }
        #expect(items.count == 6)
        #expect(items.contains { $0.imageAttachments.count == 2 })
        let video = try #require(items.flatMap(\.videoAttachments).first)
        #expect(video.posterImage != nil && video.durationSeconds == 94)
        #expect(MediaReferencePolicy.playableURL(video.mediaURL) == nil, "the reserved demo host is never streamed")
        for attachment in items.flatMap(\.attachments) {
            #expect(attachment.mediaURL.host == DemoMediaHTTPClient.host)
        }
    }
}
