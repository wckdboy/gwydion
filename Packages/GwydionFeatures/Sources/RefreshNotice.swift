import Foundation
import GwydionConnectors
import GwydionCore

/// The one refresh-trouble notice Today and Sources show, or none.
///
/// - `offline`: the device has no usable network path (`NWPathMonitor`), so nothing could be fetched. It clears
///   by itself as soon as the path is satisfied again. Failed fetches alone never say "offline": a feed whose
///   domain does not resolve is a broken source, not a lost connection.
/// - `couldNotRefresh`: the last refresh reached none of the sources it asked, while the network is up.
public enum RefreshNotice: Equatable, Sendable {
    case offline
    case couldNotRefresh

    /// - Parameters:
    ///   - report: the last full refresh.
    ///   - isNetworkAvailable: the current path; `nil` until the monitor has reported (or without one), when the
    ///     report's own offline verdict is used.
    ///   - fetchesNetwork: some active source would contact the network (demo feeds never do).
    ///   - lastReachedAt: when any source was last fetched successfully. Later than the report's start means a
    ///     source was reached since (adding a feed, reconnecting an account, a refresh that finished first), so
    ///     the report no longer describes the present, whichever order the results arrived in.
    ///   - currentSourceIDs: sources that still exist. Once every source that failed is removed, so is the notice.
    public static func current(
        report: RefreshReport?,
        isRefreshing: Bool,
        isNetworkAvailable: Bool?,
        fetchesNetwork: Bool,
        lastReachedAt: Date?,
        currentSourceIDs: Set<String>
    ) -> RefreshNotice? {
        guard !isRefreshing else { return nil }
        if isNetworkAvailable == false { return fetchesNetwork ? .offline : nil }
        guard let report, report.isTotalFailure else { return nil }
        if let lastReachedAt, lastReachedAt > report.startedAt { return nil }
        guard report.failures.contains(where: { currentSourceIDs.contains($0.sourceID) }) else { return nil }
        if report.isOffline {
            // Every source said "no connection", but the path is back (or still unknown): stale once it is back.
            return isNetworkAvailable == true ? nil : .offline
        }
        return .couldNotRefresh
    }
}
