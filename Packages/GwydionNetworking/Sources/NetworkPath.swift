import Foundation
import Network

/// Whether the device has a usable network path right now. This, not a failed fetch, decides when the app says
/// "You're offline": a feed whose domain does not resolve is a broken source, not a lost connection.
public protocol NetworkPathObserving: Sendable {
    /// `true` when the path is satisfied. Yields the current state first, then every change, until cancelled.
    func pathUpdates() -> AsyncStream<Bool>
}

/// `NWPathMonitor` (Network framework): passive, reads the system's own path state and sends nothing.
public struct SystemNetworkPathObserver: NetworkPathObserving {
    public init() {}

    public func pathUpdates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "app.gwydion.network-path", qos: .utility))
        }
    }
}
