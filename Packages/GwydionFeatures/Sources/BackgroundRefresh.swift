import Foundation
import GwydionConnectors
import GwydionCore
import Network
#if os(iOS)
import BackgroundTasks
#endif

/// The state a background refresh decides on (issue #54).
public struct BackgroundRefreshConditions: Equatable, Sendable {
    /// Settings → "Refresh in the background".
    public var isEnabled: Bool
    public var isLowPowerMode: Bool
    /// The current path is constrained (Low Data Mode).
    public var isLowDataMode: Bool
    /// `false` when the path is unsatisfied; `nil` when it could not be read in time.
    public var isNetworkAvailable: Bool?
    /// Unpaused, non-demo sources whose platform the user has not switched off.
    public var fetchableSourceCount: Int
    public var lastRefresh: Date?
    public var now: Date

    public init(
        isEnabled: Bool,
        isLowPowerMode: Bool,
        isLowDataMode: Bool,
        isNetworkAvailable: Bool?,
        fetchableSourceCount: Int,
        lastRefresh: Date?,
        now: Date
    ) {
        self.isEnabled = isEnabled
        self.isLowPowerMode = isLowPowerMode
        self.isLowDataMode = isLowDataMode
        self.isNetworkAvailable = isNetworkAvailable
        self.fetchableSourceCount = fetchableSourceCount
        self.lastRefresh = lastRefresh
        self.now = now
    }
}

public enum BackgroundRefreshDecision: Equatable, Sendable {
    case refresh
    case skip(Reason)

    public enum Reason: Equatable, Sendable {
        case disabled, lowPowerMode, lowDataMode, offline, nothingToFetch, refreshedRecently
    }
}

/// When the app may fetch while it is not open. A background refresh only fetches and stores items, exactly like
/// pull to refresh: the active edition is a frozen snapshot and never grows (new items wait for the next edition),
/// no notification is shown, and providers the user switched off stay unfetched (`FeedRefreshCoordinator`'s gate).
public enum BackgroundRefreshPolicy {
    /// Never more often than this, whatever iOS offers.
    public static let minimumInterval: TimeInterval = 60 * 60

    public static func decide(_ conditions: BackgroundRefreshConditions) -> BackgroundRefreshDecision {
        guard conditions.isEnabled else { return .skip(.disabled) }
        guard !conditions.isLowPowerMode else { return .skip(.lowPowerMode) }
        guard !conditions.isLowDataMode else { return .skip(.lowDataMode) }
        guard conditions.isNetworkAvailable != false else { return .skip(.offline) }
        guard conditions.fetchableSourceCount > 0 else { return .skip(.nothingToFetch) }
        if let last = conditions.lastRefresh, conditions.now.timeIntervalSince(last) < minimumInterval {
            return .skip(.refreshedRecently)
        }
        return .refresh
    }

    /// Whether to ask iOS for another background run: only while the setting is on. Skipped runs (Low Power Mode,
    /// offline) still ask again, so refreshing resumes when conditions allow.
    public static func shouldSchedule(isEnabled: Bool) -> Bool {
        isEnabled
    }

    /// The earliest time to ask iOS for; iOS decides the actual time from how the app is used.
    public static func earliestNextRun(after now: Date) -> Date {
        now.addingTimeInterval(minimumInterval)
    }

    /// Sources a background refresh would contact.
    static func fetchableSources(_ sources: [Source], availability: ProviderAvailability) -> [Source] {
        sources.filter { source in
            !source.isPaused && source.provider != .demo
                && availability.isAvailable(SourcePlatform.identify(feedURL: source.feedURL, provider: source.provider))
        }
    }
}

/// One reading of the network path (satisfied, Low Data Mode), for a background run that has no monitor yet.
public enum NetworkPathSnapshot {
    public struct Reading: Sendable {
        public var isAvailable: Bool?
        public var isConstrained: Bool
    }

    /// Waits at most `timeout` for the first path update; unknown availability if none arrives.
    public static func current(timeout: Duration = .seconds(2)) async -> Reading {
        await withTaskGroup(of: Reading?.self) { group in
            group.addTask {
                let probe = PathProbe()
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in probe.start(continuation) }
                } onCancel: {
                    probe.finish(nil)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? Reading(isAvailable: nil, isConstrained: false)
        }
    }
}

/// One `NWPathMonitor` reading that resumes exactly once: with the first update, or `nil` when cancelled.
private final class PathProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NetworkPathSnapshot.Reading?, Never>?
    private var finished = false
    private let monitor = NWPathMonitor()

    func start(_ continuation: CheckedContinuation<NetworkPathSnapshot.Reading?, Never>) {
        let alreadyFinished = lock.withLock {
            if finished { return true }
            self.continuation = continuation
            return false
        }
        if alreadyFinished {
            continuation.resume(returning: nil)
            return
        }
        monitor.pathUpdateHandler = { [weak self] path in
            self?.finish(NetworkPathSnapshot.Reading(isAvailable: path.status == .satisfied, isConstrained: path.isConstrained))
        }
        monitor.start(queue: DispatchQueue(label: "app.gwydion.background-path", qos: .utility))
    }

    func finish(_ reading: NetworkPathSnapshot.Reading?) {
        let waiting: CheckedContinuation<NetworkPathSnapshot.Reading?, Never>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            defer { continuation = nil }
            return continuation
        }
        monitor.cancel()
        waiting?.resume(returning: reading)
    }
}

#if os(iOS)
/// Asks iOS for the next background refresh (`BGAppRefreshTask`), or withdraws the request when the setting is off.
/// The app handles the task with SwiftUI's `.backgroundTask(.appRefresh(taskIdentifier))`.
@MainActor
public enum BackgroundRefreshScheduler {
    /// Must match `BGTaskSchedulerPermittedIdentifiers` in the app's Info.plist (project.yml).
    public static let taskIdentifier = "app.gwydion.Gwydion.refresh"

    public static func schedule(isEnabled: Bool, now: Date = .now) {
        guard BackgroundRefreshPolicy.shouldSchedule(isEnabled: isEnabled) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = BackgroundRefreshPolicy.earliestNextRun(after: now)
        // Fails in the simulator and when Background App Refresh is off for the app; nothing else to do then.
        try? BGTaskScheduler.shared.submit(request)
    }
}
#endif
