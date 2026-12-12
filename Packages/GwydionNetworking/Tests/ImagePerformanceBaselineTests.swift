import CoreGraphics
import Foundation
import ImageIO
import Testing
import GwydionCore
import GwydionNetworking

// Opt-in image decode benchmark (issue #51). Disabled unless GWYDION_PERF=1; `scripts/perf_baseline.sh`
// runs it in a release build. The source image is drawn here (synthetic), and HTTP is stubbed.

private let perfEnabled = ProcessInfo.processInfo.environment["GWYDION_PERF"] == "1"

@Suite("Image performance", .serialized, .enabled(if: perfEnabled))
struct ImagePerformanceBaselineTests {
    /// A 3000 × 2000 JPEG with noise, about the size of a full-resolution blog or social photo.
    private static func photoJPEG(width: Int = 3000, height: Int = 2000) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        var state: UInt32 = 12345
        for y in 0..<height {
            for x in 0..<width {
                state = state &* 1_664_525 &+ 1_013_904_223
                let offset = y * context.bytesPerRow + x * 4
                pixels[offset] = UInt8(truncatingIfNeeded: x / 12 + Int(state >> 28))
                pixels[offset + 1] = UInt8(truncatingIfNeeded: y / 8 + Int((state >> 24) & 0xF))
                pixels[offset + 2] = UInt8(truncatingIfNeeded: (x + y) / 20)
            }
        }
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    private static func p50(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    @Test func decodeAndDownsample() async throws {
        let jpeg = try Self.photoJPEG()
        let clock = ContinuousClock()
        var thumb: [Double] = [], card: [Double] = [], encode: [Double] = [], pipeline: [Double] = [], disk: [Double] = []
        for _ in 0..<9 {
            var start = clock.now
            _ = try ImageDecoder.downsample(jpeg, maxPixelSize: 256)
            thumb.append(Self.ms(clock.now - start))
            start = clock.now
            let decoded = try ImageDecoder.downsample(jpeg, maxPixelSize: 2048)
            card.append(Self.ms(clock.now - start))
            start = clock.now
            _ = ImageDecoder.encodeForCache(decoded)
            encode.append(Self.ms(clock.now - start))
        }
        // The whole pipeline (stubbed HTTP → decode → memory and disk caches), then a disk-cache hit in a new pipeline.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-perf-img-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let http = JPEGServer(body: jpeg)
        let requests = (0..<9).map { ImageRequest(url: URL(string: "https://images.example/\($0).jpg")!, maxPixelSize: 1200) }
        let cold = ImagePipeline(http: http, configuration: .init(diskCacheDirectory: directory))
        for request in requests {
            let start = clock.now
            _ = try await cold.image(for: request, network: .unrestricted)
            pipeline.append(Self.ms(clock.now - start))
        }
        // The disk write follows the caller's resume; wait for it before timing disk hits.
        for request in requests {
            for _ in 0..<500 where await cold.diskCache?.contains(request.cacheKey) != true {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        for request in requests {
            let warm = ImagePipeline(http: http, configuration: .init(diskCacheDirectory: directory))
            let start = clock.now
            _ = try await warm.image(for: request, network: .cacheOnly)
            disk.append(Self.ms(clock.now - start))
        }
        let values = [
            "image_source_bytes": Double(jpeg.count),
            "image_downsample_256_p50_ms": Self.p50(thumb),
            "image_downsample_2048_p50_ms": Self.p50(card),
            "image_encode_for_cache_p50_ms": Self.p50(encode),
            "image_pipeline_network_p50_ms": Self.p50(pipeline),
            "image_pipeline_disk_hit_p50_ms": Self.p50(disk),
        ]
        for (key, value) in values.sorted(by: { $0.key < $1.key }) { print("PERF \(key)=\(value)") }
        if let path = ProcessInfo.processInfo.environment["GWYDION_PERF_OUT"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            var merged = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Double] ?? [:]
            merged.merge(values) { _, new in new }
            try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys]).write(to: url)
        }
    }
}

private struct JPEGServer: HTTPClient {
    let body: Data
    func perform(_ request: HTTPRequest) async throws -> HTTPResponse {
        HTTPResponse(statusCode: 200, headers: ["Content-Type": "image/jpeg"], body: body, finalURL: request.url)
    }
}
