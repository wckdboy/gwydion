import Foundation
import GwydionCore

/// What a single image load may do on the network.
public enum ImageNetworkPolicy: Sendable, Hashable {
    /// "Load images" is off: serve only what is already cached; never contact an image host.
    case cacheOnly
    /// Default. Fetch when needed, but never over a constrained path (Low Data Mode).
    case respectsLowDataMode
    /// Fetch over any path, including Low Data Mode (only for an explicit user tap on one image).
    case unrestricted

    var networkAccess: NetworkAccessPolicy? {
        switch self {
        case .cacheOnly: return nil
        case .respectsLowDataMode: return .respectsLowDataMode
        case .unrestricted: return .unrestricted
        }
    }
}

/// One image at one display size. `maxPixelSize` is the longest edge in pixels (points × display
/// scale); it is rounded up to an `ImageSizeBucket`, and the returned image is at most that size.
public struct ImageRequest: Sendable, Hashable {
    public let url: URL
    public let maxPixelSize: Int

    public init(url: URL, maxPixelSize: Int) {
        self.url = url
        self.maxPixelSize = max(1, maxPixelSize)
    }

    public var cacheKey: ImageCacheKey {
        ImageCacheKey(url: url, bucket: ImageSizeBucket.bucket(for: maxPixelSize))
    }
}

public enum ImageLoadingError: Error, Sendable, Equatable, LocalizedError {
    /// `ImageNetworkPolicy.cacheOnly` and the image is not cached.
    case notCached

    public var errorDescription: String? {
        switch self {
        case .notCached:
            return String(localized: "Images are turned off and this image is not saved on this device.", bundle: .module)
        }
    }
}

/// Privacy-safe image loading for rows and the reader (issue #16).
///
/// - Fetches only `https` URLs without credentials or private/local hosts, through the injected
///   `HTTPClient` (for `URLSessionHTTPClient`: DNS-rebinding guard, per-hop redirect validation,
///   no cookies, ephemeral session). Sends no cookies, referrer or credentials.
/// - Requires an `image/*` response (checked before the body is read, and again after), refuses
///   SVG, caps the body at `Configuration.maxResponseBytes`, and decodes with ImageIO, downsampled
///   to the requested bucket and guarded against decompression bombs.
/// - Caches decoded bitmaps in memory (cost-bounded LRU) and re-encoded downsampled files on disk
///   (byte-budgeted LRU) in a caller-supplied directory. Purge by URL or entirely.
/// - Coalesces concurrent requests for the same image, size bucket and network policy. A
///   cancelled caller returns `CancellationError` promptly; the shared fetch is cancelled once no
///   caller is waiting for it.
public actor ImagePipeline {
    public struct Configuration: Sendable {
        /// Folder for the disk cache, e.g. `Library/Caches/Images`. `nil` keeps images in memory only.
        public var diskCacheDirectory: URL?
        public var diskByteBudget: Int
        public var memoryCostLimit: Int
        public var maxResponseBytes: Int
        public var maxSourcePixels: Int
        public var timeoutInterval: TimeInterval

        public init(
            diskCacheDirectory: URL? = nil,
            diskByteBudget: Int = ImageDiskCache.defaultByteBudget,
            memoryCostLimit: Int = 64 * 1024 * 1024,
            maxResponseBytes: Int = 10 * 1024 * 1024,
            maxSourcePixels: Int = 64_000_000,
            timeoutInterval: TimeInterval = 20
        ) {
            self.diskCacheDirectory = diskCacheDirectory
            self.diskByteBudget = diskByteBudget
            self.memoryCostLimit = memoryCostLimit
            self.maxResponseBytes = maxResponseBytes
            self.maxSourcePixels = maxSourcePixels
            self.timeoutInterval = timeoutInterval
        }
    }

    static let acceptHeader = "image/avif,image/webp,image/heic,image/jpeg,image/png,image/gif;q=0.8,image/*;q=0.5"

    public nonisolated let memoryCache: ImageMemoryCache
    public nonisolated let diskCache: ImageDiskCache?
    private let http: any HTTPClient
    private let configuration: Configuration

    private struct FlightKey: Hashable {
        let cacheKey: ImageCacheKey
        let policy: ImageNetworkPolicy
    }

    private struct Flight {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<DecodedImage, Error>]
    }

    private var flights: [FlightKey: Flight] = [:]

    /// Uses the given client. Pass a dedicated `URLSessionHTTPClient(policy: .default)` so a
    /// local-sources setting for feeds never extends to images.
    public init(http: any HTTPClient, configuration: Configuration = Configuration()) {
        self.http = http
        self.configuration = configuration
        self.memoryCache = ImageMemoryCache(costLimit: configuration.memoryCostLimit)
        self.diskCache = configuration.diskCacheDirectory.map {
            ImageDiskCache(directory: $0, byteBudget: configuration.diskByteBudget)
        }
    }

    /// Builds its own SSRF-safe client with the strict default URL policy.
    public init(configuration: Configuration = Configuration(), userAgent: String = GwydionUserAgent.value) {
        self.init(http: URLSessionHTTPClient(policy: .default, userAgent: userAgent), configuration: configuration)
    }

    /// Synchronous memory-cache lookup for the first frame of a row; never touches disk or network.
    public nonisolated func cachedImage(for request: ImageRequest) -> DecodedImage? {
        memoryCache.image(for: request.cacheKey)
    }

    /// The image at `request`'s size bucket: memory, then disk, then (if `network` allows) the host.
    public func image(for request: ImageRequest, network: ImageNetworkPolicy = .respectsLowDataMode) async throws -> DecodedImage {
        let key = request.cacheKey
        if let hit = memoryCache.image(for: key) { return hit }
        try Task.checkCancellation()
        try Self.validate(request.url)

        let flightKey = FlightKey(cacheKey: key, policy: network)
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                join(flightKey, waiter: waiter, continuation: continuation)
            }
        } onCancel: {
            Task { await self.leave(flightKey, waiter: waiter) }
        }
    }

    /// Removes every cached size of these images from memory and disk and cancels their loads.
    /// Call before or after removing a source or account, with its attachments' media and preview URLs.
    public func purge(urls: [URL]) async {
        let set = Set(urls)
        guard !set.isEmpty else { return }
        for key in flights.keys where set.contains(key.cacheKey.url) {
            cancelFlight(key)
        }
        memoryCache.remove(urls: set)
        await diskCache?.remove(set.flatMap(ImageCacheKey.allKeys(for:)))
    }

    /// Empties both caches and cancels every load (e.g. "Clear image cache", or turning images off).
    /// Empties both caches. Returns how many disk files could not be deleted (0 on success).
    @discardableResult
    public func purgeAll() async -> Int {
        for key in flights.keys { cancelFlight(key) }
        memoryCache.removeAll()
        return await diskCache?.removeAll() ?? 0
    }

    /// Bytes used by the disk cache (0 without one).
    public func diskUsage() async -> Int {
        await diskCache?.usage() ?? 0
    }

    // MARK: - Coalescing

    private func join(_ key: FlightKey, waiter: UUID, continuation: CheckedContinuation<DecodedImage, Error>) {
        if var flight = flights[key] {
            flight.waiters[waiter] = continuation
            flights[key] = flight
            return
        }
        let token = UUID()
        let http = self.http
        let disk = self.diskCache
        let configuration = self.configuration
        let task = Task {
            let outcome: Result<LoadOutcome, Error>
            do {
                outcome = .success(try await Self.load(key.cacheKey, policy: key.policy, http: http, disk: disk, configuration: configuration))
            } catch {
                outcome = .failure(error)
            }
            await self.finish(key, token: token, outcome: outcome)
        }
        flights[key] = Flight(token: token, task: task, waiters: [waiter: continuation])
    }

    private func leave(_ key: FlightKey, waiter: UUID) {
        guard var flight = flights[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flight.task.cancel()
            flights.removeValue(forKey: key)
        } else {
            flights[key] = flight
        }
    }

    private func cancelFlight(_ key: FlightKey) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        flight.task.cancel()
        for continuation in flight.waiters.values {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func finish(_ key: FlightKey, token: UUID, outcome: Result<LoadOutcome, Error>) async {
        // A purge or the last caller's cancellation removed (or replaced) this flight: drop the
        // result so a purged image is never written back.
        guard let flight = flights[key], flight.token == token else { return }
        flights.removeValue(forKey: key)
        switch outcome {
        case let .success(loaded):
            memoryCache.insert(loaded.image, for: key.cacheKey)
            for continuation in flight.waiters.values { continuation.resume(returning: loaded.image) }
            if let encoded = loaded.encodedForDisk {
                await diskCache?.store(encoded, for: key.cacheKey)
            }
        case let .failure(error):
            for continuation in flight.waiters.values { continuation.resume(throwing: error) }
        }
    }

    // MARK: - Loading (off the actor)

    private struct LoadOutcome: Sendable {
        let image: DecodedImage
        /// Bytes to write to the disk cache; `nil` when the image came from disk.
        let encodedForDisk: Data?
    }

    static func validate(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https" else {
            throw GwydionError.unsafeURL(String(localized: "Images load only over https.", bundle: .module))
        }
        // The strict default policy: no credentials, no private or local hosts, whatever the
        // feed client's local-sources setting is.
        _ = try URLValidator.validateFetchURL(url, policy: .default)
    }

    @concurrent
    private static func load(
        _ key: ImageCacheKey,
        policy: ImageNetworkPolicy,
        http: any HTTPClient,
        disk: ImageDiskCache?,
        configuration: Configuration
    ) async throws -> LoadOutcome {
        if let disk, let data = await disk.data(for: key) {
            if let image = try? ImageDecoder.downsample(data, maxPixelSize: key.bucket, maxSourcePixels: configuration.maxSourcePixels) {
                return LoadOutcome(image: image, encodedForDisk: nil)
            }
            await disk.remove([key])
        }
        guard let access = policy.networkAccess else { throw ImageLoadingError.notCached }
        try Task.checkCancellation()

        let response = try await http.perform(HTTPRequest(
            url: key.url,
            headers: ["Accept": acceptHeader],
            timeoutInterval: configuration.timeoutInterval,
            maxResponseBytes: configuration.maxResponseBytes,
            networkAccess: access,
            requiredContentTypePrefix: "image/"
        ))
        // Checked again here: an injected client may not honour `requiredContentTypePrefix`.
        let contentType = (response.headerValue(for: "Content-Type") ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard contentType.hasPrefix("image/"), !contentType.hasPrefix("image/svg") else {
            throw GwydionError.unsupported(String(localized: "Unexpected content type '\(contentType)'.", bundle: .module))
        }
        guard response.body.count <= configuration.maxResponseBytes else {
            throw GwydionError.responseTooLarge(configuration.maxResponseBytes)
        }
        try Task.checkCancellation()
        let image = try ImageDecoder.downsample(response.body, maxPixelSize: key.bucket, maxSourcePixels: configuration.maxSourcePixels)
        let encoded = disk == nil ? nil : ImageDecoder.encodeForCache(image)
        return LoadOutcome(image: image, encodedForDisk: encoded)
    }
}
