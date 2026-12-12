import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import GwydionNetworking
import GwydionCore

// Issue #16: privacy-safe image loading. Synthetic images only; no network.

// MARK: - Fixtures

/// A solid-colour PNG (or JPEG) of the given size, generated in memory.
func makeImageData(width: Int, height: Int, type: String = "public.png") -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output as CFMutableData, type as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return output as Data
}

private struct ImageStubResolver: HostResolver {
    func resolve(_ host: String) async throws -> [IPAddress] {
        switch host {
        case "internal.example": return [.v4(10 << 24 | 7)]
        default: return [.v4(93 << 24 | 184 << 16 | 216 << 8 | 34)]
        }
    }
}

/// Stub transport for image tests, separate from the redirect suite's stub so suites can run in
/// parallel. Routes by host; records each request and whether it allowed constrained networks.
final class ImageStubProtocol: URLProtocol, @unchecked Sendable {
    struct Route: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var delay: TimeInterval = 0
        var error: URLError?
    }

    struct Recorded: Sendable {
        let url: URL
        let headers: [String: String]
        let allowsConstrained: Bool
        let allowsExpensive: Bool
    }

    static let routes = Mutex<[String: Route]>([:])
    static let log = Mutex<[Recorded]>([])
    private let stopped = Mutex(false)

    static func reset(_ newRoutes: [String: Route]) {
        routes.withLock { $0 = newRoutes }
        log.withLock { $0 = [] }
    }

    static var requestedHosts: [String] { log.withLock { $0.map { $0.url.host ?? "" } } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.log.withLock {
            $0.append(Recorded(
                url: url,
                headers: request.allHTTPHeaderFields ?? [:],
                allowsConstrained: request.allowsConstrainedNetworkAccess,
                allowsExpensive: request.allowsExpensiveNetworkAccess
            ))
        }
        let route = Self.routes.withLock { $0[url.host ?? ""] } ?? Route(status: 404)
        let respond: @Sendable () -> Void = { [weak self] in
            guard let self, !self.stopped.withLock({ $0 }) else { return }
            if let error = route.error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: route.status, httpVersion: "HTTP/1.1", headerFields: route.headers)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: route.body)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if route.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + route.delay, execute: respond)
        } else {
            respond()
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-image-tests-\(UUID().uuidString)", isDirectory: true)
}

private func makePipeline(disk: URL? = nil, maxResponseBytes: Int = 10 * 1024 * 1024) -> ImagePipeline {
    ImagePipeline(
        http: URLSessionHTTPClient(resolver: ImageStubResolver(), protocolClasses: [ImageStubProtocol.self]),
        configuration: ImagePipeline.Configuration(diskCacheDirectory: disk, maxResponseBytes: maxResponseBytes)
    )
}

private let png = ["Content-Type": "image/png"]

// MARK: - Pipeline

@Suite("Image pipeline", .serialized)
struct ImagePipelineTests {
    @Test("Loads an https image and downsamples it to the requested bucket, keeping aspect ratio")
    func downsamples() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 800, height: 400))])
        let image = try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 100))
        #expect(image.pixelWidth == 128 && image.pixelHeight == 64, "100 px rounds up to the 128 bucket")
        let recorded = try #require(ImageStubProtocol.log.withLock { $0.first })
        #expect(recorded.headers["Accept"]?.hasPrefix("image/") == true)
        #expect(recorded.headers["Cookie"] == nil && recorded.headers["Referer"] == nil)
    }

    @Test("Never upscales a small image")
    func noUpscale() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 40, height: 30))])
        let image = try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/s.png")!, maxPixelSize: 1000))
        #expect(image.pixelWidth == 40 && image.pixelHeight == 30)
    }

    @Test("Refuses non-https, credentialed and private/local URLs before any request", arguments: [
        "http://img.example/a.png",
        "data:image/png;base64,AAAA",
        "https://user:pass@img.example/a.png",
        "https://127.0.0.1/a.png",
        "https://192.168.1.10/a.png",
        "https://localhost/a.png",
        "https://printer.local/a.png",
    ])
    func refusesUnsafeURLs(_ raw: String) async throws {
        ImageStubProtocol.reset([:])
        await #expect(throws: GwydionError.self) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: raw)!, maxPixelSize: 64))
        }
        #expect(ImageStubProtocol.requestedHosts.isEmpty)
    }

    @Test("Refuses a public name that resolves to a private address")
    func refusesPrivateResolution() async throws {
        ImageStubProtocol.reset(["internal.example": .init(headers: png, body: makeImageData(width: 8, height: 8))])
        await #expect(throws: GwydionError.self) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://internal.example/a.png")!, maxPixelSize: 64))
        }
        #expect(ImageStubProtocol.requestedHosts.isEmpty)
    }

    @Test("Refuses a redirect to a privately resolving host without contacting it")
    func refusesRedirectToPrivate() async throws {
        ImageStubProtocol.reset([
            "img.example": .init(status: 302, headers: ["Location": "https://internal.example/a.png"]),
            "internal.example": .init(headers: png, body: makeImageData(width: 8, height: 8)),
        ])
        await #expect(throws: GwydionError.self) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64))
        }
        #expect(ImageStubProtocol.requestedHosts == ["img.example"])
    }

    @Test("Refuses a redirect to http")
    func refusesRedirectToHTTP() async throws {
        ImageStubProtocol.reset(["img.example": .init(status: 301, headers: ["Location": "http://img.example/a.png"])])
        await #expect(throws: GwydionError.self) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64))
        }
        #expect(ImageStubProtocol.requestedHosts == ["img.example"])
    }

    @Test("Refuses non-image and SVG content types", arguments: ["text/html", "application/octet-stream", "image/svg+xml", ""])
    func refusesContentTypes(_ type: String) async throws {
        let headers = type.isEmpty ? [:] : ["Content-Type": type]
        ImageStubProtocol.reset(["img.example": .init(headers: headers, body: makeImageData(width: 8, height: 8))])
        await #expect(throws: GwydionError.self) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a")!, maxPixelSize: 64))
        }
    }

    @Test("Refuses bodies over the byte cap, declared or streamed")
    func refusesOversize() async throws {
        let big = Data(repeating: 0xAB, count: 4096)
        ImageStubProtocol.reset(["img.example": .init(headers: png.merging(["Content-Length": "4096"]) { $1 }, body: big)])
        await #expect(throws: GwydionError.responseTooLarge(1024)) {
            try await makePipeline(maxResponseBytes: 1024).image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64))
        }
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: big)])
        await #expect(throws: GwydionError.responseTooLarge(1024)) {
            try await makePipeline(maxResponseBytes: 1024).image(for: ImageRequest(url: URL(string: "https://img.example/b.png")!, maxPixelSize: 64))
        }
    }

    @Test("Refuses bytes that are not a decodable image even with an image type")
    func refusesGarbage() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: Data("<html>not an image</html>".utf8))])
        await #expect(throws: GwydionError.self) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64))
        }
    }

    @Test("Default policy keeps images off Low Data Mode paths; unrestricted allows them")
    func lowDataModeFlag() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 8, height: 8))])
        let pipeline = makePipeline()
        _ = try await pipeline.image(for: ImageRequest(url: URL(string: "https://img.example/1.png")!, maxPixelSize: 64))
        _ = try await pipeline.image(for: ImageRequest(url: URL(string: "https://img.example/2.png")!, maxPixelSize: 64), network: .unrestricted)
        let log = ImageStubProtocol.log.withLock { $0 }
        #expect(log.map(\.allowsConstrained) == [false, true])
        #expect(log.allSatisfy { $0.allowsExpensive })
    }

    @Test("A request refused for Low Data Mode surfaces as networkRestricted, not offline")
    func constrainedRefusalIsDistinct() async throws {
        let error = URLError(.notConnectedToInternet, userInfo: [
            NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue,
        ])
        ImageStubProtocol.reset(["img.example": .init(error: error)])
        await #expect(throws: GwydionError.networkRestricted) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64))
        }
    }

    @Test("Cache-only never contacts the host and reports notCached on a miss")
    func cacheOnlyMiss() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 8, height: 8))])
        await #expect(throws: ImageLoadingError.notCached) {
            try await makePipeline().image(for: ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64), network: .cacheOnly)
        }
        #expect(ImageStubProtocol.requestedHosts.isEmpty)
    }

    @Test("Memory, then disk, serve repeat requests without the network; cache-only reads disk")
    func cachesInMemoryAndOnDisk() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 300, height: 300))])
        let url = URL(string: "https://img.example/a.png")!
        let request = ImageRequest(url: url, maxPixelSize: 200)

        let first = makePipeline(disk: dir)
        #expect(first.cachedImage(for: request) == nil)
        _ = try await first.image(for: request)
        #expect(first.cachedImage(for: request) != nil)
        _ = try await first.image(for: request)
        #expect(ImageStubProtocol.requestedHosts.count == 1)
        #expect(await first.diskUsage() > 0)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.count == 1 && !files[0].contains("img.example"), "file names are hashes, never URLs")

        // A fresh pipeline (new launch) finds the downsampled file on disk.
        let second = makePipeline(disk: dir)
        let fromDisk = try await second.image(for: request, network: .cacheOnly)
        #expect(fromDisk.pixelWidth == 256)
        #expect(ImageStubProtocol.requestedHosts.count == 1)
    }

    @Test("Purging by URL and purging everything empty both caches")
    func purges() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 64, height: 64))])
        let pipeline = makePipeline(disk: dir)
        let a = URL(string: "https://img.example/a.png")!
        let b = URL(string: "https://img.example/b.png")!
        for url in [a, b] {
            _ = try await pipeline.image(for: ImageRequest(url: url, maxPixelSize: 64))
            _ = try await pipeline.image(for: ImageRequest(url: url, maxPixelSize: 512))
        }
        await pipeline.purge(urls: [a])
        #expect(pipeline.cachedImage(for: ImageRequest(url: a, maxPixelSize: 64)) == nil)
        #expect(pipeline.cachedImage(for: ImageRequest(url: a, maxPixelSize: 512)) == nil)
        #expect(pipeline.cachedImage(for: ImageRequest(url: b, maxPixelSize: 64)) != nil)
        await #expect(throws: ImageLoadingError.notCached) {
            try await pipeline.image(for: ImageRequest(url: a, maxPixelSize: 64), network: .cacheOnly)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)

        await pipeline.purgeAll()
        #expect(pipeline.cachedImage(for: ImageRequest(url: b, maxPixelSize: 64)) == nil)
        #expect(await pipeline.diskUsage() == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test("Concurrent requests for the same image and bucket share one fetch")
    func coalesces() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 64, height: 64), delay: 0.3)])
        let pipeline = makePipeline()
        let request = ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 100)
        let same = ImageRequest(url: request.url, maxPixelSize: 120)   // same 128 bucket
        async let one = pipeline.image(for: request)
        async let two = pipeline.image(for: same)
        async let three = pipeline.image(for: request)
        let images = try await [one, two, three]
        #expect(images[0] == images[1] && images[1] == images[2])
        #expect(ImageStubProtocol.requestedHosts.count == 1)
    }

    @Test("A cancelled caller returns promptly while another caller still gets the image")
    func cancellationIsPerCaller() async throws {
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 64, height: 64), delay: 0.5)])
        let pipeline = makePipeline()
        let request = ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64)
        let cancelled = Task { try await pipeline.image(for: request) }
        let kept = Task { try await pipeline.image(for: request) }
        try await Task.sleep(for: .milliseconds(100))
        let clock = ContinuousClock()
        let start = clock.now
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(clock.now - start < .milliseconds(400), "the cancelled caller must not wait for the fetch")
        let image = try await kept.value
        #expect(image.pixelWidth == 64)
        #expect(ImageStubProtocol.requestedHosts.count == 1)
    }

    @Test("When every caller cancels, the shared fetch is cancelled and nothing is cached")
    func lastCancellationStopsFetch() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        ImageStubProtocol.reset(["img.example": .init(headers: png, body: makeImageData(width: 64, height: 64), delay: 0.4)])
        let pipeline = makePipeline(disk: dir)
        let request = ImageRequest(url: URL(string: "https://img.example/a.png")!, maxPixelSize: 64)
        let task = Task { try await pipeline.image(for: request) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        _ = await task.result
        try await Task.sleep(for: .milliseconds(600))
        #expect(pipeline.cachedImage(for: request) == nil)
        #expect(await pipeline.diskUsage() == 0)
    }
}

// MARK: - Decoder and caches

@Suite("Image decoding")
struct ImageDecoderTests {
    @Test("Downsamples JPEG and PNG to the longest edge")
    func longestEdge() throws {
        for type in ["public.png", "public.jpeg"] {
            let image = try ImageDecoder.downsample(makeImageData(width: 1000, height: 250, type: type), maxPixelSize: 200)
            #expect(image.pixelWidth == 200 && image.pixelHeight == 50)
        }
    }

    @Test("Refuses sources above the pixel limit (decompression-bomb guard)")
    func pixelLimit() {
        #expect(throws: GwydionError.self) {
            try ImageDecoder.downsample(makeImageData(width: 400, height: 400), maxPixelSize: 64, maxSourcePixels: 100_000)
        }
    }

    @Test("Re-encoded cache data decodes back to the same size")
    func reencode() throws {
        let image = try ImageDecoder.downsample(makeImageData(width: 300, height: 100), maxPixelSize: 150)
        let data = try #require(ImageDecoder.encodeForCache(image))
        let again = try ImageDecoder.downsample(data, maxPixelSize: 150)
        #expect(again.pixelWidth == 150 && again.pixelHeight == 50)
    }

    @Test("Size buckets round up and cap")
    func buckets() {
        #expect(ImageSizeBucket.bucket(for: 1) == 64)
        #expect(ImageSizeBucket.bucket(for: 64) == 64)
        #expect(ImageSizeBucket.bucket(for: 65) == 128)
        #expect(ImageSizeBucket.bucket(for: 3000) == 4096)
        #expect(ImageSizeBucket.bucket(for: 99_999) == 4096)
    }
}

@Suite("Image caches")
struct ImageCacheTests {
    private func decoded(_ side: Int) throws -> DecodedImage {
        try ImageDecoder.downsample(makeImageData(width: side, height: side), maxPixelSize: side)
    }

    @Test("Memory cache evicts least recently used entries over its cost limit")
    func memoryLRU() throws {
        let image = try decoded(32)               // 32 × 32 × 4 = 4096 bytes
        let cache = ImageMemoryCache(costLimit: image.byteCost * 2)
        let keys = (0..<3).map { ImageCacheKey(url: URL(string: "https://img.example/\($0)")!, bucket: 64) }
        cache.insert(image, for: keys[0])
        cache.insert(image, for: keys[1])
        _ = cache.image(for: keys[0])              // 0 is now more recent than 1
        cache.insert(image, for: keys[2])
        #expect(cache.image(for: keys[0]) != nil)
        #expect(cache.image(for: keys[1]) == nil)
        #expect(cache.image(for: keys[2]) != nil)
        #expect(cache.totalCost <= cache.costLimit)
        cache.remove(urls: [keys[0].url])
        #expect(cache.image(for: keys[0]) == nil && cache.count == 1)
    }

    @Test("Disk cache stays within its byte budget, evicting least recently used files")
    func diskLRU() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tick = Mutex(0.0)
        let now: @Sendable () -> Date = { tick.withLock { $0 += 1; return Date(timeIntervalSince1970: 1_800_000_000 + $0) } }
        let cache = ImageDiskCache(directory: dir, byteBudget: 2500, now: now)
        let keys = (0..<3).map { ImageCacheKey(url: URL(string: "https://img.example/\($0)")!, bucket: 64) }
        let blob = Data(repeating: 1, count: 1000)
        await cache.store(blob, for: keys[0])
        await cache.store(blob, for: keys[1])
        _ = await cache.data(for: keys[0])         // touch 0
        await cache.store(blob, for: keys[2])      // 3000 > 2500: evict the least recent (1)
        #expect(await cache.contains(keys[0]))
        #expect(await !cache.contains(keys[1]))
        #expect(await cache.contains(keys[2]))
        #expect(await cache.usage() == 2000)

        // A file larger than the whole budget is not stored.
        await cache.store(Data(repeating: 2, count: 3000), for: keys[1])
        #expect(await !cache.contains(keys[1]))

        // Last-use order survives a relaunch: a new instance rebuilds its index from the folder.
        let reopened = ImageDiskCache(directory: dir, byteBudget: 2500, now: now)
        #expect(await reopened.usage() == 2000)
        #expect(await reopened.data(for: keys[2]) == blob)

        await reopened.remove([keys[2]])
        #expect(await reopened.usage() == 1000)

        // Deletion failures are reported and the byte count stays true to what is still on disk.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        let failures = await reopened.removeAll()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        #expect(failures == 1)
        #expect(await reopened.usage() == 1000)

        #expect(await reopened.removeAll() == 0)
        #expect(await reopened.usage() == 0)
    }
}
