import Foundation
import Testing
@testable import GwydionCore

@Suite("WCAGContrast")
struct WCAGContrastTests {
    @Test("Reference ratios: black/white is 21:1, identical colours are 1:1")
    func referenceRatios() throws {
        let bw = try #require(WCAGContrast.contrastRatio(hexA: "#000000", hexB: "#FFFFFF"))
        #expect(abs(bw - 21) < 0.001)
        let same = try #require(WCAGContrast.contrastRatio(hexA: "#29463C", hexB: "29463C"))
        #expect(abs(same - 1) < 0.0001)
        let symmetric = WCAGContrast.contrastRatio(hexA: "#FFFFFF", hexB: "#000000")
        #expect(symmetric == bw)
    }

    @Test("Relative luminance matches WCAG reference values")
    func luminance() throws {
        #expect(try #require(WCAGContrast.relativeLuminance(hex: "#FFFFFF")) == 1)
        #expect(try #require(WCAGContrast.relativeLuminance(hex: "#000000")) == 0)
        // #777777 is the classic ~4.48:1-on-white grey.
        let grey = try #require(WCAGContrast.contrastRatio(hexA: "#777777", hexB: "#FFFFFF"))
        #expect(grey > 4.47 && grey < 4.49)
    }

    @Test("Invalid hex strings yield nil", arguments: ["", "#FFF", "#GGGGGG", "#1234567", "red"])
    func invalidHex(_ hex: String) {
        #expect(WCAGContrast.relativeLuminance(hex: hex) == nil)
        #expect(WCAGContrast.contrastRatio(hexA: hex, hexB: "#FFFFFF") == nil)
    }

    struct Pair: Sendable, CustomTestStringConvertible {
        let name: String
        let foreground: String
        let background: String
        var testDescription: String { "\(name) \(foreground) on \(background)" }
    }

    static let textPairs: [Pair] = [
        Pair(name: "light ink/canvas", foreground: GwydionPaletteHex.lightInk, background: GwydionPaletteHex.lightCanvas),
        Pair(name: "light ink/canvasTop", foreground: GwydionPaletteHex.lightInk, background: GwydionPaletteHex.lightCanvasTop),
        Pair(name: "light ink/raised", foreground: GwydionPaletteHex.lightInk, background: GwydionPaletteHex.lightRaised),
        Pair(name: "light muted/canvas", foreground: GwydionPaletteHex.lightMuted, background: GwydionPaletteHex.lightCanvas),
        Pair(name: "light muted/canvasTop", foreground: GwydionPaletteHex.lightMuted, background: GwydionPaletteHex.lightCanvasTop),
        Pair(name: "light muted/raised", foreground: GwydionPaletteHex.lightMuted, background: GwydionPaletteHex.lightRaised),
        Pair(name: "light accent/canvas", foreground: GwydionPaletteHex.lightAccent, background: GwydionPaletteHex.lightCanvas),
        Pair(name: "light accent/canvasTop", foreground: GwydionPaletteHex.lightAccent, background: GwydionPaletteHex.lightCanvasTop),
        Pair(name: "light accent/raised", foreground: GwydionPaletteHex.lightAccent, background: GwydionPaletteHex.lightRaised),
        // Text and glyphs on accent fills (selected rows, prominent buttons).
        Pair(name: "light canvas/accent", foreground: GwydionPaletteHex.lightCanvas, background: GwydionPaletteHex.lightAccent),
        Pair(name: "dark ink/canvas", foreground: GwydionPaletteHex.darkInk, background: GwydionPaletteHex.darkCanvas),
        Pair(name: "dark ink/canvasTop", foreground: GwydionPaletteHex.darkInk, background: GwydionPaletteHex.darkCanvasTop),
        Pair(name: "dark ink/raised", foreground: GwydionPaletteHex.darkInk, background: GwydionPaletteHex.darkRaised),
        Pair(name: "dark muted/canvas", foreground: GwydionPaletteHex.darkMuted, background: GwydionPaletteHex.darkCanvas),
        Pair(name: "dark muted/canvasTop", foreground: GwydionPaletteHex.darkMuted, background: GwydionPaletteHex.darkCanvasTop),
        Pair(name: "dark muted/raised", foreground: GwydionPaletteHex.darkMuted, background: GwydionPaletteHex.darkRaised),
        Pair(name: "dark accent/canvas", foreground: GwydionPaletteHex.darkAccent, background: GwydionPaletteHex.darkCanvas),
        Pair(name: "dark accent/canvasTop", foreground: GwydionPaletteHex.darkAccent, background: GwydionPaletteHex.darkCanvasTop),
        Pair(name: "dark accent/raised", foreground: GwydionPaletteHex.darkAccent, background: GwydionPaletteHex.darkRaised),
        // Text and glyphs on accent fills (selected rows, prominent buttons).
        Pair(name: "dark canvas/accent", foreground: GwydionPaletteHex.darkCanvas, background: GwydionPaletteHex.darkAccent),
    ]

    @Test("Every palette text pair meets WCAG AA 4.5:1", arguments: textPairs)
    func paletteMeetsAA(_ pair: Pair) throws {
        let ratio = try #require(WCAGContrast.contrastRatio(hexA: pair.foreground, hexB: pair.background))
        #expect(ratio >= 4.5, "\(pair.testDescription) is \(ratio):1")
    }
}

@Suite("EditionSnapshot helpers")
struct EditionSnapshotTests {
    private func snapshot(_ entries: [(String, EditionEntryState, Bool)]) -> EditionSnapshot {
        let edition = Edition(
            id: "ed1",
            title: "Today",
            createdAt: Date(timeIntervalSince1970: 0),
            cutoffAt: Date(timeIntervalSince1970: 0),
            timezoneIdentifier: "UTC"
        )
        return EditionSnapshot(
            edition: edition,
            entries: entries.enumerated().map { index, spec in
                EditionEntry(editionID: "ed1", itemID: spec.0, position: index, completionState: spec.1, isFiltered: spec.2)
            }
        )
    }

    @Test("Visible and filtered entries partition the edition in order")
    func partitions() {
        let snap = snapshot([("a", .unread, false), ("b", .unread, true), ("c", .read, false), ("d", .skipped, true)])
        #expect(snap.visibleEntries.map(\.itemID) == ["a", "c"])
        #expect(snap.filteredEntries.map(\.itemID) == ["b", "d"])
        #expect(snap.handledVisibleCount == 1)
        #expect(!snap.isReadyToComplete)
    }

    @Test("Filtered unread entries do not block completion")
    func filteredDoNotBlock() {
        let snap = snapshot([("a", .read, false), ("b", .unread, true), ("c", .skipped, false)])
        #expect(snap.handledVisibleCount == 2)
        #expect(snap.isReadyToComplete)
    }

    @Test("An empty edition is trivially complete")
    func emptyIsReady() {
        let snap = snapshot([])
        #expect(snap.isReadyToComplete)
        #expect(snap.handledVisibleCount == 0)
    }

    @Test("Entry IDs combine edition and item")
    func entryID() {
        #expect(EditionEntry(editionID: "e", itemID: "i", position: 0).id == "e::i")
    }

    @Test("Edition defaults are active with policy version edition-v1")
    func editionDefaults() {
        let edition = Edition(id: "e", title: "t", createdAt: .distantPast, cutoffAt: .distantPast, timezoneIdentifier: "UTC")
        #expect(edition.status == .active)
        #expect(edition.policyVersion == "edition-v1")
        #expect(edition.omittedCount == 0)
    }
}

@Suite("Core model behaviour")
struct CoreModelTests {
    @Test("ItemState.isHandled is true for read or skipped only")
    func itemStateHandled() {
        #expect(!ItemState(itemID: "a").isHandled)
        #expect(!ItemState(itemID: "a", savedAt: Date()).isHandled)
        #expect(ItemState(itemID: "a", readAt: Date()).isHandled)
        #expect(ItemState(itemID: "a", skippedAt: Date()).isHandled)
    }

    @Test("Open feed capability default advertises only what Phase 1 does: read the timeline")
    func capabilities() {
        let caps = ConnectorCapabilities.openFeedDefault
        #expect(caps == [.readTimeline])
        #expect(!caps.contains(.media))
        #expect(!caps.contains(.pagination))
        #expect(!caps.contains(.write))
        #expect(!caps.contains(.auth))
        #expect(caps.labels == ["Read Timeline"])
        // Storage default column value (1) must stay in sync with openFeedDefault.
        #expect(caps.rawValue == 1)
    }

    @Test("Capability labels are listed in a stable order")
    func capabilityLabels() {
        let all: ConnectorCapabilities = [.readTimeline, .readPublicItem, .media, .search, .pagination, .auth, .deletionReconciliation, .write, .embed]
        #expect(all.labels == ["Read Timeline", "Read Item", "Media", "Search", "Pagination", "Auth", "Deletion Sync", "Write", "Embed"])
        #expect(ConnectorCapabilities().labels.isEmpty)
    }

    @Test("Rate-limited error description includes the retry delay")
    func errorDescriptions() {
        #expect(GwydionError.rateLimited(retryAfter: 120).errorDescription?.contains("120") == true)
        #expect(GwydionError.rateLimited(retryAfter: nil).errorDescription == "Source rate limited.")
        #expect(GwydionError.unsafeURL("x").errorDescription?.contains("x") == true)
    }

    @Test("FixedClock always returns its date")
    func fixedClock() {
        let date = Date(timeIntervalSince1970: 1_000)
        let clock = FixedClock(date: date)
        #expect(clock.now() == date)
        #expect(clock.now() == date)
    }
}
