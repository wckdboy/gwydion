import Foundation
import Synchronization
import Testing
import GwydionCore
import GwydionStorage
@testable import GwydionEditions

private let utc = TimeZone(identifier: "UTC")!
private let unbounded = EditionPolicy(readingWindow: nil, itemBudget: nil)

private struct Harness {
    let store: GwydionStore
    let clock: MutableClock
    let engine: EditionEngine

    func ingest(_ items: [FeedItem], sourceID: String = "a") async throws {
        _ = try await store.ingest(items: items, cursor: nil, sourceID: sourceID, fetchedAt: clock.now())
    }
}

private func harness(
    sources: [Source] = [makeSource("a")],
    timeZone: @escaping @Sendable () -> TimeZone = { utc }
) async throws -> Harness {
    let store = try await makeStore(sources: sources)
    let clock = MutableClock(t0)
    let ids = SequentialIDs()
    let engine = EditionEngine(
        items: store,
        editions: store,
        clock: clock,
        timeZone: timeZone,
        makeID: { ids.next() }
    )
    return Harness(store: store, clock: clock, engine: engine)
}

/// Three unhandled items ingested an hour before `t0`, newest first: i0, i1, i2.
private func threeItems() -> [FeedItem] {
    (0..<3).map { makeItem("i\($0)", publishedAt: t0.addingTimeInterval(-hours(1 + Double($0))), ingestedAt: t0.addingTimeInterval(-hours(1))) }
}

@Suite("EditionEngine")
struct EditionEngineTests {
    @Test("startNewEdition freezes membership: later ingests do not change current() but raise newArrivalsCount")
    func freezesMembership() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        let started = try await h.engine.startNewEdition(policy: unbounded)
        #expect(started.entries.map(\.itemID) == ["i0", "i1", "i2"])
        #expect(started.edition.cutoffAt == t0)
        #expect(try await h.engine.newArrivalsCount() == 0)

        h.clock.advance(by: hours(2))
        try await h.ingest([
            makeItem("new1", publishedAt: t0.addingTimeInterval(hours(2)), ingestedAt: h.clock.now()),
            makeItem("new2", publishedAt: t0.addingTimeInterval(-hours(10)), ingestedAt: h.clock.now()),
            // Re-ingesting an existing member with an edited title must not reorder or expand.
            makeItem("i2", title: "Edited i2", publishedAt: t0.addingTimeInterval(hours(3)), ingestedAt: h.clock.now()),
        ])

        let current = try #require(try await h.engine.current())
        #expect(current.entries.map(\.itemID) == ["i0", "i1", "i2"])
        #expect(current.entries.map(\.position) == [0, 1, 2])
        #expect(current.edition == started.edition)
        #expect(try await h.engine.newArrivalsCount() == 2)
    }

    @Test("setState read/skip/unread mirrors into ItemState, and undo restores unread")
    func setStateMirrors() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        _ = try await h.engine.startNewEdition(policy: unbounded)

        h.clock.advance(by: 60)
        let afterRead = try await h.engine.setState(.read, itemID: "i0")
        #expect(afterRead.entries.first { $0.itemID == "i0" }?.completionState == .read)
        var state = try await h.store.itemState(itemID: "i0")
        #expect(state.readAt == t0.addingTimeInterval(60))
        #expect(state.skippedAt == nil)

        try await h.engine.setState(.skipped, itemID: "i0")
        state = try await h.store.itemState(itemID: "i0")
        #expect(state.skippedAt != nil)
        #expect(state.readAt == nil)
        #expect(try await h.engine.current()?.entries.first?.completionState == .skipped)

        try await h.engine.setState(.unread, itemID: "i0")
        state = try await h.store.itemState(itemID: "i0")
        #expect(!state.isHandled)
        #expect(try await h.engine.current()?.entries.first?.completionState == .unread)
    }

    @Test("setState preserves the saved flag")
    func setStateKeepsSaved() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        try await h.store.saveItemState(ItemState(itemID: "i1", savedAt: t0))
        _ = try await h.engine.startNewEdition(policy: unbounded)
        try await h.engine.setState(.read, itemID: "i1")
        #expect(try await h.store.itemState(itemID: "i1").savedAt == t0)
    }

    @Test("complete() throws notReadyToComplete until every visible entry is handled")
    func completion() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        let started = try await h.engine.startNewEdition(policy: unbounded)

        await #expect(throws: EditionEngineError.notReadyToComplete(remaining: 3)) { try await h.engine.complete() }
        try await h.engine.setState(.read, itemID: "i0")
        try await h.engine.setState(.skipped, itemID: "i1")
        await #expect(throws: EditionEngineError.notReadyToComplete(remaining: 1)) { try await h.engine.complete() }

        try await h.engine.setState(.read, itemID: "i2")
        let done = try await h.engine.complete()
        #expect(done.edition.status == .completed)
        #expect(try await h.store.editionStatus(started.edition.id) == "completed")
        #expect(try await h.engine.current() == nil)
        await #expect(throws: EditionEngineError.noActiveEdition) { try await h.engine.complete() }
    }

    @Test("Operations without an active edition or on unknown items fail clearly")
    func errors() async throws {
        let h = try await harness()
        await #expect(throws: EditionEngineError.noActiveEdition) { try await h.engine.setState(.read, itemID: "x") }
        await #expect(throws: EditionEngineError.noActiveEdition) { try await h.engine.restoreFiltered(itemID: "x") }
        try await h.ingest(threeItems())
        _ = try await h.engine.startNewEdition(policy: unbounded)
        await #expect(throws: EditionEngineError.entryNotFound("ghost")) { try await h.engine.setState(.read, itemID: "ghost") }
        #expect(try await h.store.itemStates(itemIDs: ["ghost"]).isEmpty, "no state written for unknown items")
    }

    @Test("An empty edition can be completed immediately")
    func emptyEdition() async throws {
        let h = try await harness()
        let started = try await h.engine.startNewEdition(policy: unbounded)
        #expect(started.entries.isEmpty)
        #expect(try await h.engine.complete().edition.status == .completed)
    }

    @Test("restoreFiltered moves an entry back to visible, records the override and then blocks completion")
    func restoreFiltered() async throws {
        let h = try await harness()
        try await h.ingest([
            makeItem("v", publishedAt: t0.addingTimeInterval(-hours(1)), ingestedAt: t0.addingTimeInterval(-hours(1))),
            makeItem("f", title: "Sponsored deal", publishedAt: t0.addingTimeInterval(-hours(2)), ingestedAt: t0.addingTimeInterval(-hours(1))),
        ])
        let policy = EditionPolicy(readingWindow: nil, itemBudget: nil, filterRules: [FilterRule(id: "r", keyword: "sponsored")])
        let started = try await h.engine.startNewEdition(policy: policy)
        #expect(started.visibleEntries.map(\.itemID) == ["v"])
        #expect(started.filteredEntries.map(\.itemID) == ["f"])

        try await h.engine.setState(.read, itemID: "v")
        #expect(try await h.engine.current()?.isReadyToComplete == true)

        let restored = try await h.engine.restoreFiltered(itemID: "f")
        #expect(restored.visibleEntries.map(\.itemID) == ["v", "f"])
        let current = try #require(try await h.engine.current())
        #expect(current.filteredEntries.isEmpty)
        #expect(current.entries.first { $0.itemID == "f" }?.filterExplanation == nil)
        #expect(!current.isReadyToComplete)
        #expect(try await h.store.itemState(itemID: "f").userOverride)
        await #expect(throws: EditionEngineError.notReadyToComplete(remaining: 1)) { try await h.engine.complete() }
    }

    @Test("Deleting an item removes it from the active edition without reordering the others")
    func deletionReconciliation() async throws {
        let h = try await harness()
        let items = (0..<4).map { makeItem("i\($0)", publishedAt: t0.addingTimeInterval(-hours(1 + Double($0))), ingestedAt: t0.addingTimeInterval(-hours(1))) }
        try await h.ingest(items)
        _ = try await h.engine.startNewEdition(policy: unbounded)
        try await h.engine.setState(.read, itemID: "i0")

        try await h.store.deleteItem(id: "i1")

        let current = try #require(try await h.engine.current())
        #expect(current.entries.map(\.itemID) == ["i0", "i2", "i3"])
        #expect(current.entries.map(\.position) == [0, 2, 3])
        #expect(current.entries.first?.completionState == .read)
        await #expect(throws: EditionEngineError.notReadyToComplete(remaining: 2)) { try await h.engine.complete() }
    }

    @Test("Access revocation (item no longer readable) is reconciled and persisted")
    func revocationReconciliation() async throws {
        let store = try await makeStore()
        let clock = MutableClock(t0)
        _ = try await store.ingest(items: threeItems(), cursor: nil, sourceID: "a", fetchedAt: t0)
        let revoking = RevokingItemRepository(base: store)
        let engine = EditionEngine(items: revoking, editions: store, clock: clock, timeZone: { utc }, makeID: { "ed-revoke" })
        _ = try await engine.startNewEdition(policy: unbounded)

        revoking.revoke("i1")
        let current = try #require(try await engine.current())
        #expect(current.entries.map(\.itemID) == ["i0", "i2"])
        #expect(current.entries.map(\.position) == [0, 2])
        #expect(try await store.editionEntryIDs("ed-revoke") == ["i0", "i2"], "reconciliation must be persisted")
        await #expect(throws: EditionEngineError.entryNotFound("i1")) { try await engine.setState(.read, itemID: "i1") }

        revoking.unrevoke("i1")
        #expect(try await engine.current()?.entries.map(\.itemID) == ["i0", "i2"], "reconciliation never re-adds entries")
    }

    @Test("Starting a new edition while one is unfinished supersedes it and leaves unhandled items unread")
    func supersede() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        let first = try await h.engine.startNewEdition(policy: unbounded)
        try await h.engine.setState(.read, itemID: "i0")

        h.clock.advance(by: hours(1))
        try await h.ingest([makeItem("later", publishedAt: h.clock.now(), ingestedAt: h.clock.now())])
        h.clock.advance(by: hours(1))
        let second = try await h.engine.startNewEdition(policy: unbounded)

        #expect(try await h.store.editionStatus(first.edition.id) == "superseded")
        #expect(second.edition.id != first.edition.id)
        #expect(second.entries.map(\.itemID) == ["later", "i1", "i2"])
        #expect(try await h.engine.current()?.edition.id == second.edition.id)
        for id in ["i1", "i2"] {
            #expect(try await !h.store.itemState(itemID: id).isHandled, "\(id) must not be silently marked handled")
        }
        // The old edition keeps its frozen entries for history.
        #expect(try await h.store.editionEntryIDs(first.edition.id) == ["i0", "i1", "i2"])
    }

    @Test("Starting a new edition after every entry was handled marks the previous one completed")
    func previousFullyHandled() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        let first = try await h.engine.startNewEdition(policy: unbounded)
        for id in ["i0", "i1", "i2"] { try await h.engine.setState(.read, itemID: id) }
        h.clock.advance(by: 60)
        let second = try await h.engine.startNewEdition(policy: unbounded)
        #expect(try await h.store.editionStatus(first.edition.id) == "completed")
        #expect(second.entries.isEmpty)
    }

    @Test("Budget-omitted items stay unread and appear in the next edition")
    func omittedItemsCarryOver() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        let first = try await h.engine.startNewEdition(policy: EditionPolicy(readingWindow: nil, itemBudget: 2))
        #expect(first.entries.map(\.itemID) == ["i0", "i1"])
        #expect(first.edition.omittedCount == 1)
        #expect(try await !h.store.itemState(itemID: "i2").isHandled)

        try await h.engine.setState(.read, itemID: "i0")
        try await h.engine.setState(.skipped, itemID: "i1")
        try await h.engine.complete()
        h.clock.advance(by: 60)
        let second = try await h.engine.startNewEdition(policy: EditionPolicy(readingWindow: nil, itemBudget: 2))
        #expect(second.entries.map(\.itemID) == ["i2"])
    }

    @Test("Paused sources and items outside the reading window are not included")
    func pausedAndWindow() async throws {
        let h = try await harness(sources: [makeSource("a"), makeSource("p", isPaused: true)])
        try await h.ingest([
            makeItem("recent", publishedAt: t0.addingTimeInterval(-hours(1)), ingestedAt: t0.addingTimeInterval(-hours(1))),
            makeItem("stale", publishedAt: t0.addingTimeInterval(-hours(24 * 8)), ingestedAt: t0.addingTimeInterval(-hours(1))),
        ])
        try await h.ingest([makeItem(sourceID: "p", "paused", publishedAt: t0, ingestedAt: t0)], sourceID: "p")
        let snap = try await h.engine.startNewEdition(policy: .default)
        #expect(snap.entries.map(\.itemID) == ["recent"])
    }

    @Test("Time zone changes do not rewrite an existing edition")
    func timeZoneStable() async throws {
        let zone = TimeZoneBox()
        let h = try await harness(timeZone: { zone.value })
        try await h.ingest(threeItems())
        let started = try await h.engine.startNewEdition(policy: unbounded)
        zone.value = TimeZone(identifier: "Pacific/Pago_Pago")!
        let current = try #require(try await h.engine.current())
        #expect(current.edition.timezoneIdentifier == utc.identifier)
        #expect(current.edition.title == started.edition.title)
        #expect(EditionEngine.title(for: t0, in: utc) != EditionEngine.title(for: t0, in: TimeZone(identifier: "Pacific/Pago_Pago")!))
    }

    @Test("newArrivalsCount without an active edition counts every unread item")
    func newArrivalsWithoutEdition() async throws {
        let h = try await harness()
        try await h.ingest(threeItems())
        #expect(try await h.engine.newArrivalsCount() == 3)
    }
}

final class TimeZoneBox: Sendable {
    private let zone = Mutex(TimeZone(identifier: "UTC")!)
    var value: TimeZone {
        get { zone.withLock { $0 } }
        set { zone.withLock { $0 = newValue } }
    }
}

/// Wraps the real store and hides "revoked" items from reads, simulating provider access
/// revocation without deleting rows.
final class RevokingItemRepository: ItemRepository, Sendable {
    private let base: GwydionStore
    private let revoked: Mutex<Set<String>>

    init(base: GwydionStore) {
        self.base = base
        self.revoked = Mutex([])
    }

    private var revokedSnapshot: Set<String> { revoked.withLock { $0 } }
    func revoke(_ id: String) { _ = revoked.withLock { $0.insert(id) } }
    func unrevoke(_ id: String) { _ = revoked.withLock { $0.remove(id) } }

    func ingest(items: [FeedItem], cursor: FetchCursor?, sourceID: String, fetchedAt: Date) async throws -> IngestSummary {
        try await base.ingest(items: items, cursor: cursor, sourceID: sourceID, fetchedAt: fetchedAt)
    }
    func listItems(sourceID: String?, limit: Int, offset: Int) async throws -> [FeedItem] {
        let hidden = revokedSnapshot
        return try await base.listItems(sourceID: sourceID, limit: limit, offset: offset).filter { !hidden.contains($0.id) }
    }
    func items(ids: [String]) async throws -> [FeedItem] {
        let hidden = revokedSnapshot
        return try await base.items(ids: ids).filter { !hidden.contains($0.id) }
    }
    func item(id: String) async throws -> FeedItem? {
        try await items(ids: [id]).first
    }
    func deleteItem(id: String) async throws { try await base.deleteItem(id: id) }
    func itemState(itemID: String) async throws -> ItemState { try await base.itemState(itemID: itemID) }
    func itemStates(itemIDs: [String]) async throws -> [String: ItemState] { try await base.itemStates(itemIDs: itemIDs) }
    func saveItemState(_ state: ItemState) async throws { try await base.saveItemState(state) }
    func countUnreadItems(ingestedAfter date: Date?) async throws -> Int { try await base.countUnreadItems(ingestedAfter: date) }
    func listEditionCandidates(ingestedAtOrBefore cutoff: Date, publishedOnOrAfter windowStart: Date?) async throws -> [FeedItem] {
        let hidden = revokedSnapshot
        return try await base.listEditionCandidates(ingestedAtOrBefore: cutoff, publishedOnOrAfter: windowStart).filter { !hidden.contains($0.id) }
    }
}
