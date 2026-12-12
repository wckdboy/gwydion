import Foundation
import GwydionCore
import Synchronization

public enum SourceRefreshOutcome: Sendable, Equatable {
    case updated(IngestSummary)
    case notModified
    case skippedPaused
    case deferred(until: Date)
    case unsupported
    case failed(GwydionError)
}

public struct SourceRefreshResult: Sendable, Equatable {
    public let sourceID: String
    public let sourceTitle: String
    public let outcome: SourceRefreshOutcome

    public init(sourceID: String, sourceTitle: String, outcome: SourceRefreshOutcome) {
        self.sourceID = sourceID
        self.sourceTitle = sourceTitle
        self.outcome = outcome
    }

    public var isFailure: Bool {
        if case .failed = outcome { return true }
        return false
    }
}

public struct RefreshReport: Sendable, Equatable {
    public let startedAt: Date
    public let finishedAt: Date
    public let results: [SourceRefreshResult]
    /// The run was cancelled before it finished (a background refresh that iOS cut short). Its results are
    /// incomplete, so callers keep their previous report instead of showing this one.
    public let wasCancelled: Bool

    public init(startedAt: Date, finishedAt: Date, results: [SourceRefreshResult], wasCancelled: Bool = false) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.results = results
        self.wasCancelled = wasCancelled
    }

    public var failures: [SourceRefreshResult] { results.filter(\.isFailure) }

    public var insertedCount: Int {
        results.reduce(0) { total, result in
            if case let .updated(summary) = result.outcome { return total + summary.insertedCount }
            return total
        }
    }

    /// Some sources failed and others were reached. Paused, deferred and unsupported sources were not asked, so
    /// they do not make an all-failed refresh look partial.
    public var isPartialSuccess: Bool {
        !failures.isEmpty && failures.count < attempted.count
    }

    /// Sources the refresh actually tried to fetch (paused, deferred and unsupported ones were not asked).
    private var attempted: [SourceRefreshResult] {
        results.filter { result in
            switch result.outcome {
            case .updated, .notModified, .failed: true
            case .skippedPaused, .deferred, .unsupported: false
            }
        }
    }

    /// Every source that was asked failed, so nothing new arrived (cached content is all there is).
    public var isTotalFailure: Bool {
        let attempted = attempted
        return !attempted.isEmpty && attempted.allSatisfy(\.isFailure)
    }

    /// A total failure in which every source reported that the device is offline.
    public var isOffline: Bool {
        isTotalFailure && attempted.allSatisfy { $0.outcome == .failed(.offline) }
    }
}

/// One shared refresh run and the callers waiting on it. The run is cancelled when the last waiting caller is.
private final class SharedRefresh: Sendable {
    let task: Task<RefreshReport, Never>
    /// Callers waiting and not cancelled.
    private let waiting = Mutex(0)

    init(task: Task<RefreshReport, Never>) {
        self.task = task
    }

    func wait() async -> RefreshReport {
        waiting.withLock { $0 += 1 }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            let remaining = waiting.withLock { count in
                count -= 1
                return count
            }
            if remaining <= 0 { task.cancel() }
        }
    }
}

/// Actor-isolated fetch coordination (GWYDION.md §8): bounded concurrency, per-source failure
/// isolation, `Retry-After` honouring, conditional GET via stored cursors, and cursor persistence
/// only inside the item ingest transaction.
public actor FeedRefreshCoordinator {
    public typealias ConnectorResolver = @Sendable (Source) -> (any FeedConnector)?

    private let sources: any SourceRepository
    private let items: any ItemRepository
    private let connectorFor: ConnectorResolver
    private let clock: any Clock
    private let maxConcurrentSources: Int
    private let pageSize: Int
    private var inFlight: SharedRefresh?

    public init(
        sources: any SourceRepository,
        items: any ItemRepository,
        connectorFor: @escaping ConnectorResolver,
        clock: any Clock = SystemClock(),
        maxConcurrentSources: Int = 4,
        pageSize: Int = 200
    ) {
        self.sources = sources
        self.items = items
        self.connectorFor = connectorFor
        self.clock = clock
        self.maxConcurrentSources = max(1, maxConcurrentSources)
        self.pageSize = max(1, pageSize)
    }

    /// Refreshes every source. Concurrent callers share one in-flight refresh instead of
    /// starting duplicate network work.
    ///
    /// Cancelling a caller (SwiftUI's `.backgroundTask` when iOS ends the run) reaches the shared run once every
    /// caller waiting on it has been cancelled: the fetches stop, in-flight requests are cancelled, and the report
    /// comes back with `wasCancelled`. A caller that is still waiting keeps the run going.
    public func refreshAll(reason: FetchReason = .manualRefresh) async -> RefreshReport {
        let shared: SharedRefresh
        if let inFlight, !inFlight.task.isCancelled {
            shared = inFlight
        } else {
            shared = SharedRefresh(task: Task { await self.performRefreshAll(reason: reason) })
            inFlight = shared
        }
        let report = await shared.wait()
        if inFlight === shared { inFlight = nil }
        return report
    }

    public func refresh(sourceID: String, reason: FetchReason = .manualRefresh) async -> SourceRefreshResult? {
        guard let source = try? await sources.source(id: sourceID) else { return nil }
        return await refresh(source: source, reason: reason)
    }

    private func performRefreshAll(reason: FetchReason) async -> RefreshReport {
        let startedAt = clock.now()
        let all: [Source]
        do {
            all = try await sources.listSources()
        } catch {
            return RefreshReport(startedAt: startedAt, finishedAt: clock.now(), results: [])
        }

        var results: [SourceRefreshResult] = []
        await withTaskGroup(of: SourceRefreshResult.self) { group in
            var iterator = all.makeIterator()
            var running = 0
            while running < maxConcurrentSources, let next = iterator.next() {
                group.addTask { await self.refresh(source: next, reason: reason) }
                running += 1
            }
            while let finished = await group.next() {
                results.append(finished)
                if Task.isCancelled { continue }
                if let next = iterator.next() {
                    group.addTask { await self.refresh(source: next, reason: reason) }
                }
            }
        }
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, $0) })
        results.sort { (order[$0.sourceID] ?? 0) < (order[$1.sourceID] ?? 0) }
        return RefreshReport(startedAt: startedAt, finishedAt: clock.now(), results: results, wasCancelled: Task.isCancelled)
    }

    private func refresh(source: Source, reason: FetchReason) async -> SourceRefreshResult {
        func result(_ outcome: SourceRefreshOutcome) -> SourceRefreshResult {
            SourceRefreshResult(sourceID: source.id, sourceTitle: source.title, outcome: outcome)
        }
        guard !source.isPaused else { return result(.skippedPaused) }
        guard let connector = connectorFor(source) else { return result(.unsupported) }

        let now = clock.now()
        let cursor = try? await sources.cursor(forSourceID: source.id)
        if let retryAfter = cursor?.retryAfter, retryAfter > now {
            return result(.deferred(until: retryAfter))
        }

        do {
            try Task.checkCancellation()
            let page = try await connector.fetch(
                FetchRequest(source: source, cursor: cursor, pageSize: pageSize, reason: reason)
            )
            try Task.checkCancellation()
            var nextCursor = page.nextCursor
            nextCursor?.retryAfter = nil
            let summary = try await items.ingest(
                items: page.notModified ? [] : page.items,
                cursor: nextCursor,
                sourceID: source.id,
                fetchedAt: clock.now()
            )
            if let resolved = page.resolvedSourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !resolved.isEmpty,
               source.title.isEmpty || source.title == source.feedURL.host
            {
                var renamed = source
                renamed.title = resolved
                renamed.siteURL = source.siteURL ?? page.resolvedSiteURL
                renamed.health = .healthy
                renamed.lastFetchedAt = clock.now()
                renamed.lastErrorMessage = nil
                try? await sources.upsertSource(renamed)
            }
            return result(page.notModified ? .notModified : .updated(summary))
        } catch {
            // A cancelled run (the caller went away) is not the source's fault: whatever the client threw for the
            // cancelled request (`CancellationError`, a cancelled `URLError` mapped to a typed error), the source's
            // health and error message stay as they were.
            if error is CancellationError || Task.isCancelled {
                return result(.failed(.transient(String(localized: "Refresh cancelled.", bundle: .module))))
            }
            let typed = (error as? GwydionError) ?? .transient(error.localizedDescription)
            await recordFailure(typed, source: source, now: now)
            return result(.failed(typed))
        }
    }

    private func recordFailure(_ error: GwydionError, source: Source, now: Date) async {
        let health: SourceHealth
        switch error {
        case .unauthorized, .forbidden:
            health = .unauthorized
        case let .rateLimited(retryAfter):
            health = .rateLimited
            try? await sources.deferFetch(
                sourceID: source.id,
                until: now.addingTimeInterval(retryAfter ?? 15 * 60)
            )
        default:
            health = .failed
        }
        try? await sources.updateSourceHealth(
            id: source.id,
            health: health,
            lastFetchedAt: nil,
            errorMessage: error.errorDescription
        )
    }
}
