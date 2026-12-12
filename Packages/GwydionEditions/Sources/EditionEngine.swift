import Foundation
import GwydionCore

public enum EditionEngineError: Error, Sendable, Equatable, LocalizedError {
    case noActiveEdition
    case entryNotFound(String)
    case notReadyToComplete(remaining: Int)

    /// User-visible message, resolved from this package's `Localizable.xcstrings` (Foundation only).
    public var errorDescription: String? {
        switch self {
        case .noActiveEdition:
            return String(localized: "There is no active edition.", bundle: .module)
        case let .entryNotFound(itemID):
            return String(localized: "Item \(itemID) is not part of the active edition.", bundle: .module)
        case let .notReadyToComplete(remaining):
            return String(localized: "\(remaining) entries still need to be read or skipped.", bundle: .module)
        }
    }
}

/// Actor-isolated owner of the active edition: creation, explicit read/skip/undo, filtered review,
/// completion and deletion reconciliation. New data never expands an active edition.
public actor EditionEngine {
    private let items: any ItemRepository
    private let editions: any EditionRepository
    private let sources: (any SourceRepository)?
    private let clock: any Clock
    private let timeZone: @Sendable () -> TimeZone
    private let makeID: @Sendable () -> String

    public init(
        items: any ItemRepository,
        editions: any EditionRepository,
        sources: (any SourceRepository)? = nil,
        clock: any Clock = SystemClock(),
        timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current },
        makeID: @escaping @Sendable () -> String = { "ed_" + UUID().uuidString.lowercased() }
    ) {
        self.items = items
        self.editions = editions
        self.sources = sources
        self.clock = clock
        self.timeZone = timeZone
        self.makeID = makeID
    }

    /// The active edition, reconciled against deletions and access revocations.
    public func current() async throws -> EditionSnapshot? {
        guard let snapshot = try await editions.activeEdition() else { return nil }
        let ids = snapshot.entries.map(\.itemID)
        // Existence only: hydrating every entry's item and attachments here made each read/skip cost
        // tens of milliseconds on a large edition (issue #51).
        let accessible = try await items.accessibleItemIDs(ids)
        let missing = ids.filter { !accessible.contains($0) }
        guard !missing.isEmpty else { return snapshot }
        try await editions.removeEditionEntries(editionID: snapshot.edition.id, missingItemIDs: missing)
        return EditionBuilder.reconcile(snapshot, accessibleItemIDs: accessible)
    }

    /// Freezes a new edition. A still-active edition is marked `superseded`, never completed,
    /// and its unhandled items stay unread. When the engine has a `SourceRepository`, source titles
    /// are used for source-title keywords and in reasons such as "duplicate of a post from …".
    public func startNewEdition(policy: EditionPolicy = .default) async throws -> EditionSnapshot {
        let now = clock.now()
        if let previous = try await editions.activeEdition() {
            let status: EditionStatus = previous.isReadyToComplete ? .completed : .superseded
            try await editions.setEditionStatus(editionID: previous.edition.id, status: status)
        }
        let snapshot = try await buildEdition(policy: policy, now: now)
        try await editions.saveEditionSnapshot(snapshot)
        return snapshot
    }

    /// Whether an edition started now would show at least one entry: the same build as `startNewEdition`, but
    /// nothing is saved and the active edition is left alone. Lets a shortcut avoid starting an empty edition.
    public func newEditionWouldShowEntries(policy: EditionPolicy = .default) async throws -> Bool {
        try await !buildEdition(policy: policy, now: clock.now()).visibleEntries.isEmpty
    }

    private func buildEdition(policy: EditionPolicy, now: Date) async throws -> EditionSnapshot {
        let zone = timeZone()
        let windowStart = policy.readingWindow.map { now.addingTimeInterval(-$0) }
        let candidates = try await items.listEditionCandidates(
            ingestedAtOrBefore: now,
            publishedOnOrAfter: windowStart
        )
        var sourceTitles: [String: String] = [:]
        for source in try await sources?.listSources() ?? [] {
            sourceTitles[source.id] = source.title
        }
        return EditionBuilder.build(
            id: makeID(),
            title: Self.title(for: now, in: zone),
            candidates: candidates,
            policy: policy,
            createdAt: now,
            cutoff: now,
            timeZone: zone,
            sourceTitles: sourceTitles
        )
    }

    /// Explicitly marks an entry read, skipped, or (undo) unread, mirroring it into `ItemState`.
    @discardableResult
    public func setState(_ state: EditionEntryState, itemID: String) async throws -> EditionSnapshot {
        guard var snapshot = try await current() else { throw EditionEngineError.noActiveEdition }
        guard let index = snapshot.entries.firstIndex(where: { $0.itemID == itemID }) else {
            throw EditionEngineError.entryNotFound(itemID)
        }
        let now = clock.now()
        var itemState = try await items.itemState(itemID: itemID)
        switch state {
        case .read:
            itemState.readAt = now
            itemState.skippedAt = nil
        case .skipped:
            itemState.skippedAt = now
            itemState.readAt = nil
        case .unread:
            itemState.readAt = nil
            itemState.skippedAt = nil
        }
        try await items.saveItemState(itemState)
        try await editions.updateEditionEntry(
            editionID: snapshot.edition.id,
            itemID: itemID,
            completionState: state,
            isFiltered: nil,
            filterExplanation: nil
        )
        snapshot.entries[index].completionState = state
        return snapshot
    }

    /// Moves a filtered entry back into the edition (user override; reversible review).
    @discardableResult
    public func restoreFiltered(itemID: String) async throws -> EditionSnapshot {
        guard var snapshot = try await current() else { throw EditionEngineError.noActiveEdition }
        guard let index = snapshot.entries.firstIndex(where: { $0.itemID == itemID }) else {
            throw EditionEngineError.entryNotFound(itemID)
        }
        var itemState = try await items.itemState(itemID: itemID)
        itemState.userOverride = true
        try await items.saveItemState(itemState)
        let entry = snapshot.entries[index]
        try await editions.updateEditionEntry(
            editionID: snapshot.edition.id,
            itemID: itemID,
            completionState: entry.completionState,
            isFiltered: false,
            filterExplanation: nil
        )
        snapshot.entries[index].isFiltered = false
        snapshot.entries[index].filterExplanation = nil
        snapshot.entries[index].filterAction = nil
        return snapshot
    }

    /// Completes the edition only when every accessible visible entry has been handled.
    @discardableResult
    public func complete() async throws -> EditionSnapshot {
        guard var snapshot = try await current() else { throw EditionEngineError.noActiveEdition }
        guard snapshot.isReadyToComplete else {
            let remaining = snapshot.visibleEntries.count - snapshot.handledVisibleCount
            throw EditionEngineError.notReadyToComplete(remaining: remaining)
        }
        try await editions.setEditionStatus(editionID: snapshot.edition.id, status: .completed)
        snapshot.edition.status = .completed
        return snapshot
    }

    /// Unhandled items that arrived after the active edition's cutoff (shown behind a banner).
    public func newArrivalsCount() async throws -> Int {
        guard let snapshot = try await editions.activeEdition() else {
            return try await items.countUnreadItems(ingestedAfter: nil)
        }
        return try await items.countUnreadItems(ingestedAfter: snapshot.edition.cutoffAt)
    }

    static func title(for date: Date, in zone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .complete, time: .omitted)
        style.timeZone = zone
        return date.formatted(style)
    }
}
