import Foundation
import Network
import WebKit

/// Live `WebsiteDataStoreManaging`: persistent `WKWebsiteDataStore`s named by identifier (iOS 17+).
///
/// Only whole stores are created or deleted. Gwydion never reads, copies or exports what a store contains.
@MainActor
public final class WebKitDataStores: WebsiteDataStoreManaging {
    public init() {}

    /// WebKit's class-level store functions crash (null run loop inside WebKit) when nothing in the process has
    /// initialized WebKit yet, as on "Remove All Spaces" before any space was opened. Creating any WebKit API object
    /// initializes it; an empty, never-used non-persistent store holds no data.
    private static var webKitReady: WKWebsiteDataStore?

    private static func ensureWebKitInitialized() {
        if webKitReady == nil { webKitReady = WKWebsiteDataStore.nonPersistent() }
    }

    /// The space's own persistent store. WebKit creates it on first use.
    public static func store(for id: UUID) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: id)
    }

    public func removeStore(_ id: UUID) async throws {
        // WebKit refuses while a web view still holds the store; a torn-down view can take a moment to be released.
        Self.ensureWebKitInitialized()
        var lastError: (any Error)?
        for delay in [0, 300, 1_000, 2_500] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? CancellationError()
    }

    public func allStoreIDs() async -> [UUID] {
        Self.ensureWebKitInitialized()
        return await WKWebsiteDataStore.allDataStoreIdentifiers
    }
}

/// Whether the current network path is in Low Data Mode, read once before a space's web view is configured.
/// WebKit has no Low Data Mode switch of its own; in Low Data Mode a space waits for a tap before playing any media.
enum LowDataMode {
    static func isOn() async -> Bool {
        let monitor = NWPathMonitor()
        let stream = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.isConstrained)
                continuation.finish()
            }
            monitor.start(queue: DispatchQueue(label: "app.gwydion.webspaces.lowdata"))
        }
        defer { monitor.cancel() }
        for await constrained in stream { return constrained }
        return false
    }
}
