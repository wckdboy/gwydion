import Foundation
import GwydionCore
import Synchronization

/// Requested display sizes are rounded up to one of these longest-edge pixel buckets, so a few
/// cache entries serve every layout. Requests above the largest bucket are capped at it.
public enum ImageSizeBucket {
    public static let all = [64, 128, 256, 512, 1024, 2048, 4096]

    public static func bucket(for maxPixelSize: Int) -> Int {
        all.first { $0 >= maxPixelSize } ?? all[all.count - 1]
    }
}

/// Cache identity: a hash of the image URL plus the size bucket. The URL itself never appears in a
/// file name.
public struct ImageCacheKey: Sendable, Hashable {
    public let url: URL
    public let bucket: Int
    public let digest: String

    public init(url: URL, bucket: Int) {
        self.url = url
        self.bucket = bucket
        self.digest = ContentHasher.sha256Hex("gwydion-image:v1|\(url.absoluteString)|\(bucket)")
    }

    /// Every key the URL can have, one per bucket (used by purging).
    public static func allKeys(for url: URL) -> [ImageCacheKey] {
        ImageSizeBucket.all.map { ImageCacheKey(url: url, bucket: $0) }
    }
}

/// Cost-bounded, least-recently-used in-memory cache of decoded bitmaps. Thread-safe and
/// synchronous so the UI can check it while laying out a row without a suspension point.
public final class ImageMemoryCache: Sendable {
    private struct Entry {
        let image: DecodedImage
        let cost: Int
        var lastAccess: UInt64
    }

    private struct State {
        var entries: [ImageCacheKey: Entry] = [:]
        var totalCost = 0
        var clock: UInt64 = 0
    }

    public let costLimit: Int
    private let state = Mutex(State())

    public init(costLimit: Int = 64 * 1024 * 1024) {
        self.costLimit = max(0, costLimit)
    }

    public var totalCost: Int { state.withLock { $0.totalCost } }
    public var count: Int { state.withLock { $0.entries.count } }

    public func image(for key: ImageCacheKey) -> DecodedImage? {
        state.withLock { state in
            guard var entry = state.entries[key] else { return nil }
            state.clock += 1
            entry.lastAccess = state.clock
            state.entries[key] = entry
            return entry.image
        }
    }

    public func insert(_ image: DecodedImage, for key: ImageCacheKey) {
        let cost = image.byteCost
        guard cost <= costLimit else { return }
        state.withLock { state in
            if let old = state.entries.removeValue(forKey: key) { state.totalCost -= old.cost }
            state.clock += 1
            state.entries[key] = Entry(image: image, cost: cost, lastAccess: state.clock)
            state.totalCost += cost
            guard state.totalCost > costLimit else { return }
            for (victim, entry) in state.entries.sorted(by: { $0.value.lastAccess < $1.value.lastAccess }) {
                guard state.totalCost > costLimit else { break }
                state.entries.removeValue(forKey: victim)
                state.totalCost -= entry.cost
            }
        }
    }

    public func remove(urls: Set<URL>) {
        state.withLock { state in
            for key in state.entries.keys where urls.contains(key.url) {
                if let entry = state.entries.removeValue(forKey: key) { state.totalCost -= entry.cost }
            }
        }
    }

    public func removeAll() {
        state.withLock { $0 = State() }
    }
}

/// On-disk cache of downsampled, re-encoded images in a caller-supplied directory (the app passes a
/// folder under `Library/Caches`). Bounded by `byteBudget` with least-recently-used eviction; the
/// file modification date records last use so the order survives relaunches. Files are written
/// atomically with complete-until-first-unlock protection on iOS and excluded from backup.
public actor ImageDiskCache {
    public static let defaultByteBudget = 500 * 1024 * 1024
    static let fileExtension = "gwimg"

    public nonisolated let directory: URL
    public nonisolated let byteBudget: Int

    private struct Record {
        var size: Int
        var lastAccess: Date
    }

    private var index: [String: Record]?
    private var totalBytes = 0
    private let now: @Sendable () -> Date

    public init(directory: URL, byteBudget: Int = ImageDiskCache.defaultByteBudget) {
        self.init(directory: directory, byteBudget: byteBudget, now: { Date() })
    }

    init(directory: URL, byteBudget: Int, now: @escaping @Sendable () -> Date) {
        self.directory = directory
        self.byteBudget = max(0, byteBudget)
        self.now = now
    }

    /// Bytes currently stored.
    public func usage() -> Int {
        loadIndexIfNeeded()
        return totalBytes
    }

    public func contains(_ key: ImageCacheKey) -> Bool {
        loadIndexIfNeeded()
        return index?[key.digest] != nil
    }

    public func data(for key: ImageCacheKey) -> Data? {
        loadIndexIfNeeded()
        guard index?[key.digest] != nil else { return nil }
        let url = fileURL(key.digest)
        guard let data = try? Data(contentsOf: url) else {
            forget(key.digest)
            return nil
        }
        let accessed = now()
        index?[key.digest]?.lastAccess = accessed
        try? FileManager.default.setAttributes([.modificationDate: accessed], ofItemAtPath: url.path)
        return data
    }

    public func store(_ data: Data, for key: ImageCacheKey) {
        loadIndexIfNeeded()
        guard data.count <= byteBudget else { return }
        do {
            try ensureDirectory()
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            let url = fileURL(key.digest)
            try data.write(to: url, options: options)
            let accessed = now()
            try? FileManager.default.setAttributes([.modificationDate: accessed], ofItemAtPath: url.path)
            if let old = index?[key.digest] { totalBytes -= old.size }
            index?[key.digest] = Record(size: data.count, lastAccess: accessed)
            totalBytes += data.count
            evictIfNeeded()
        } catch {
            // Best effort: a failed write only means the image is fetched again later.
        }
    }

    public func remove(_ keys: [ImageCacheKey]) {
        loadIndexIfNeeded()
        for key in keys {
            try? FileManager.default.removeItem(at: fileURL(key.digest))
            forget(key.digest)
        }
    }

    /// Deletes every cached file in the directory, including ones from earlier runs. Returns how many files
    /// could not be deleted; when any remain, the index is rebuilt from disk so `usage()` stays accurate.
    @discardableResult
    public func removeAll() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var failures = 0
        for file in files where file.pathExtension == Self.fileExtension {
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                failures += 1
            }
        }
        if failures == 0 {
            index = [:]
            totalBytes = 0
        } else {
            index = nil
            totalBytes = 0
        }
        return failures
    }

    // MARK: - Private

    private func fileURL(_ digest: String) -> URL {
        directory.appendingPathComponent(digest).appendingPathExtension(Self.fileExtension)
    }

    private func forget(_ digest: String) {
        if let old = index?.removeValue(forKey: digest) { totalBytes -= old.size }
    }

    private func ensureDirectory() throws {
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try? mutable.setResourceValues(values)
    }

    private func loadIndexIfNeeded() {
        guard index == nil else { return }
        var loaded: [String: Record] = [:]
        var total = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        for file in files where file.pathExtension == Self.fileExtension {
            let values = try? file.resourceValues(forKeys: Set(keys))
            let size = values?.fileSize ?? 0
            loaded[file.deletingPathExtension().lastPathComponent] = Record(
                size: size,
                lastAccess: values?.contentModificationDate ?? .distantPast
            )
            total += size
        }
        index = loaded
        totalBytes = total
        evictIfNeeded()
    }

    private func evictIfNeeded() {
        guard totalBytes > byteBudget, let current = index else { return }
        for (digest, record) in current.sorted(by: { ($0.value.lastAccess, $0.key) < ($1.value.lastAccess, $1.key) }) {
            guard totalBytes > byteBudget else { break }
            try? FileManager.default.removeItem(at: fileURL(digest))
            index?.removeValue(forKey: digest)
            totalBytes -= record.size
        }
    }
}
