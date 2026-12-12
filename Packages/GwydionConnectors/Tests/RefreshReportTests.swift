import Foundation
import Testing
import GwydionCore
@testable import GwydionConnectors

/// The refresh status the UI shows (issue #41): partial failure, total failure and offline are told apart, and
/// sources that were not asked (paused, deferred, unsupported) never count as failures or successes.
@Suite("RefreshReport status")
struct RefreshReportTests {
    private func report(_ outcomes: [SourceRefreshOutcome]) -> RefreshReport {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let results = outcomes.enumerated().map { index, outcome in
            SourceRefreshResult(sourceID: "s\(index)", sourceTitle: "Source \(index)", outcome: outcome)
        }
        return RefreshReport(startedAt: date, finishedAt: date, results: results)
    }

    private let updated = SourceRefreshOutcome.updated(IngestSummary(sourceID: "s", insertedCount: 1, updatedCount: 0, totalProcessed: 1))

    @Test("Every source offline is a total failure and offline")
    func allOffline() {
        let report = report([.failed(.offline), .failed(.offline), .skippedPaused])
        #expect(report.isTotalFailure)
        #expect(report.isOffline)
        #expect(!report.isPartialSuccess)
    }

    @Test("Mixed failures are a total failure but not offline")
    func mixedFailures() {
        let report = report([.failed(.offline), .failed(.forbidden)])
        #expect(report.isTotalFailure)
        #expect(!report.isOffline)
    }

    @Test("One success makes it partial, never total or offline")
    func partial() {
        let report = report([.failed(.offline), updated])
        #expect(report.isPartialSuccess)
        #expect(!report.isTotalFailure)
        #expect(!report.isOffline)
    }

    @Test("Not modified counts as reached")
    func notModified() {
        let report = report([.notModified, .failed(.offline)])
        #expect(!report.isTotalFailure)
    }

    @Test("Online with one dead domain: partial, not offline")
    func onlineWithOneDeadDomain() {
        let report = report([updated, .failed(.hostNotFound("gone.example")), .notModified])
        #expect(report.isPartialSuccess)
        #expect(!report.isTotalFailure)
        #expect(!report.isOffline)
        #expect(report.failures.map(\.sourceID) == ["s1"])
    }

    @Test("Only dead domains: a total failure that is not offline")
    func onlyDeadDomains() {
        let report = report([.failed(.hostNotFound("a.example")), .failed(.hostNotFound("b.example"))])
        #expect(report.isTotalFailure)
        #expect(!report.isOffline)
    }

    @Test("Nothing attempted is not a failure")
    func nothingAttempted() {
        let report = report([.skippedPaused, .deferred(until: .now), .unsupported])
        #expect(!report.isTotalFailure)
        #expect(!report.isOffline)
        #expect(!report.isPartialSuccess)
    }
}
