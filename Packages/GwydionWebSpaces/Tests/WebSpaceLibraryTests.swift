import Foundation
import Testing
@testable import GwydionWebSpaces

// Issue #43 / ADR-0006: data-store lifecycle of web spaces, behind protocols (no WebKit stores are touched).

@MainActor
private final class FakeDataStores: WebsiteDataStoreManaging {
    var existing: Set<UUID> = []
    var removed: [UUID] = []
    var failing: Set<UUID> = []

    func removeStore(_ id: UUID) async throws {
        if failing.contains(id) { throw CocoaError(.fileWriteUnknown) }
        removed.append(id)
        existing.remove(id)
    }

    var listings = 0

    func allStoreIDs() async -> [UUID] {
        listings += 1
        return Array(existing)
    }
}

@MainActor
private final class MemoryState: WebSpaceStatePersisting {
    var state = WebSpaceLibraryState()
    var saves = 0
    var hasSavedState = true

    func load() -> WebSpaceLibraryState { state }
    func save(_ state: WebSpaceLibraryState) {
        self.state = state
        saves += 1
    }
}

@MainActor
private func makeLibrary(
    _ state: MemoryState = MemoryState(),
    _ stores: FakeDataStores = FakeDataStores(),
    uploads: WebSpaceUploads = WebSpaceUploads(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("gwydion-tests-uploads-\(UUID().uuidString)", isDirectory: true))
) -> (WebSpaceLibrary, MemoryState, FakeDataStores) {
    (WebSpaceLibrary(persistence: state, dataStores: stores, uploads: uploads), state, stores)
}

@MainActor
@Suite("Web space store lifecycle")
struct WebSpaceLibraryTests {
    @Test("Each space gets its own store; adding the same platform twice makes two isolated spaces")
    func uniqueStores() throws {
        let (library, state, _) = makeLibrary()
        let x = WebSpaceCatalog.suggestion(id: "x")!
        let a = library.add(x), b = library.add(x)
        let custom = try library.addCustom(address: "social.example", title: " ").get()
        #expect(Set([a.dataStoreID, b.dataStoreID, custom.dataStoreID]).count == 3)
        #expect(custom.title == "social.example")
        #expect(custom.allowedHosts == ["social.example"])
        #expect(state.state.spaces.map(\.id) == [a.id, b.id, custom.id])
    }

    @Test("Custom spaces reject non-HTTPS and private addresses without adding anything")
    func customValidation() {
        let (library, _, _) = makeLibrary()
        #expect(library.addCustom(address: "http://example.com") == .failure(.notHTTPS))
        guard case .failure(.unsafe) = library.addCustom(address: "https://192.168.1.10") else {
            Issue.record("private address accepted")
            return
        }
        #expect(library.spaces.isEmpty)
    }

    @Test("Sign out gives the space a new store and deletes the old one")
    func signOutRotatesAndDeletes() async {
        let (library, state, stores) = makeLibrary()
        let space = library.add(WebSpaceCatalog.suggestion(id: "reddit")!)
        library.markIntroduced(space.id)
        await library.signOut(spaceID: space.id)
        let after = library.space(id: space.id)!
        #expect(after.dataStoreID != space.dataStoreID)
        #expect(stores.removed == [space.dataStoreID])
        #expect(library.pendingStoreRemovals.isEmpty)
        #expect(state.state.spaces.first?.dataStoreID == after.dataStoreID)
        // The honest label is shown again after signing out.
        #expect(library.needsIntroduction(space.id))
    }

    @Test("A store is deleted only after its last web view is torn down")
    func waitsForTeardown() async throws {
        let (library, _, stores) = makeLibrary()
        let space = library.add(WebSpaceCatalog.suggestion(id: "x")!)
        library.webViewOpened(storeID: space.dataStoreID) // main view
        library.webViewOpened(storeID: space.dataStoreID) // sign-in popup
        await library.signOut(spaceID: space.id)
        #expect(stores.removed.isEmpty, "Deleted while web views still used the store")
        #expect(library.pendingStoreRemovals == [space.dataStoreID])
        library.webViewClosed(storeID: space.dataStoreID)
        await library.resumePendingRemovals()
        #expect(stores.removed.isEmpty)
        library.webViewClosed(storeID: space.dataStoreID)
        // The last close starts the deletion.
        for _ in 0..<50 where stores.removed.isEmpty { await Task.yield() }
        #expect(stores.removed == [space.dataStoreID])
        #expect(library.pendingStoreRemovals.isEmpty)
    }

    @Test("A failed deletion is kept, saved, and retried on the next launch")
    func failedRemovalRetried() async {
        let state = MemoryState(), stores = FakeDataStores()
        let (library, _, _) = makeLibrary(state, stores)
        let space = library.add(WebSpaceCatalog.suggestion(id: "tiktok")!)
        stores.failing = [space.dataStoreID]
        await library.remove(spaceID: space.id)
        #expect(library.spaces.isEmpty)
        #expect(state.state.pendingStoreRemovals == [space.dataStoreID])

        // Next launch: a new library from the saved state.
        stores.failing = []
        let (relaunched, _, _) = makeLibrary(state, stores)
        #expect(relaunched.pendingStoreRemovals == [space.dataStoreID])
        await relaunched.resumePendingRemovals()
        #expect(stores.removed == [space.dataStoreID])
        #expect(state.state.pendingStoreRemovals.isEmpty)
    }

    @Test("The pending deletion is saved before the store is deleted (crash safety)")
    func savedBeforeDeleting() async {
        let state = MemoryState(), stores = FakeDataStores()
        let (library, _, _) = makeLibrary(state, stores)
        let space = library.add(WebSpaceCatalog.suggestion(id: "x")!)
        library.webViewOpened(storeID: space.dataStoreID)
        await library.remove(spaceID: space.id)
        // Still in use, so not deleted yet, but recorded.
        #expect(state.state.spaces.isEmpty)
        #expect(state.state.pendingStoreRemovals == [space.dataStoreID])
    }

    @Test("Remove all deletes every space's store and any store left behind")
    func removeAll() async {
        let (library, state, stores) = makeLibrary()
        let a = library.add(WebSpaceCatalog.suggestion(id: "x")!)
        let b = library.add(WebSpaceCatalog.suggestion(id: "instagram")!)
        let orphan = UUID()
        stores.existing = [a.dataStoreID, b.dataStoreID, orphan]
        await library.removeAll()
        #expect(library.spaces.isEmpty)
        #expect(Set(stores.removed) == [a.dataStoreID, b.dataStoreID, orphan])
        #expect(state.state.pendingStoreRemovals.isEmpty)
    }

    @Test("At launch, stores no space owns are deleted (for example after the saved spaces could not be read)")
    func orphansDeletedAtLaunch() async {
        let state = MemoryState(), stores = FakeDataStores()
        let (library, _, _) = makeLibrary(state, stores)
        let kept = library.add(WebSpaceCatalog.suggestion(id: "x")!)
        let orphan = UUID(), lostAfterUnreadableState = UUID()
        stores.existing = [kept.dataStoreID, orphan, lostAfterUnreadableState]

        let (relaunched, _, _) = makeLibrary(state, stores)
        await relaunched.cleanUpAtLaunch()
        #expect(Set(stores.removed) == [orphan, lostAfterUnreadableState])
        #expect(stores.existing == [kept.dataStoreID])
        #expect(relaunched.space(id: kept.id) != nil)
        #expect(state.state.pendingStoreRemovals.isEmpty)
        #expect(relaunched.storedDataStoreCount == 1)
    }

    @Test("An orphan still used by a web view is not deleted at launch")
    func orphanInUseKept() async {
        let (library, _, stores) = makeLibrary()
        let orphan = UUID()
        stores.existing = [orphan]
        library.webViewOpened(storeID: orphan)
        await library.cleanUpAtLaunch()
        #expect(stores.removed.isEmpty)
    }

    @Test("A failed orphan deletion is saved and retried")
    func orphanDeletionFailureSaved() async {
        let (library, state, stores) = makeLibrary()
        let orphan = UUID()
        stores.existing = [orphan]
        stores.failing = [orphan]
        await library.cleanUpAtLaunch()
        #expect(state.state.pendingStoreRemovals == [orphan])
        #expect(library.hasStoredData)
        stores.failing = []
        await library.resumePendingRemovals()
        #expect(stores.removed == [orphan])
    }

    @Test("Remove All is offered whenever a store exists, even with no space listed")
    func removeAllOfferedForOrphans() async {
        let (library, _, stores) = makeLibrary()
        await library.refreshStoreInventory()
        #expect(!library.hasStoredData)
        stores.existing = [UUID()]
        await library.refreshStoreInventory()
        #expect(library.spaces.isEmpty)
        #expect(library.hasStoredData)
        await library.removeAll()
        #expect(stores.existing.isEmpty)
        #expect(!library.hasStoredData)
    }

    @Test("A pending deletion of a store that does not exist is dropped, not retried forever")
    func missingStoreForgotten() async {
        let (library, state, stores) = makeLibrary()
        let neverOpened = library.add(WebSpaceCatalog.suggestion(id: "x")!)
        stores.failing = [neverOpened.dataStoreID] // WebKit refuses: there is no such store
        await library.remove(spaceID: neverOpened.id)
        #expect(state.state.pendingStoreRemovals == [neverOpened.dataStoreID])
        await library.cleanUpAtLaunch()
        #expect(library.pendingStoreRemovals.isEmpty)
        #expect(state.state.pendingStoreRemovals.isEmpty)
        #expect(!library.hasStoredData)
    }

    @Test("Without any saved state, launch does not ask WebKit for stores")
    func noSavedStateSkipsWebKit() async {
        let state = MemoryState(), stores = FakeDataStores()
        state.hasSavedState = false
        stores.existing = [UUID()] // would be deleted if asked
        let (library, _, _) = makeLibrary(state, stores)
        await library.cleanUpAtLaunch()
        await library.refreshStoreInventory()
        #expect(stores.removed.isEmpty)
        #expect(stores.listings == 0)
        #expect(!library.hasStoredData)
    }

    @Test("Upload copies are deleted at launch and by Remove All")
    func uploadsCleared() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-tests-uploads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let uploads = WebSpaceUploads(root: root)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("gwydion-upload-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let (library, _, _) = makeLibrary(uploads: uploads)
        _ = try uploads.copies(of: [source])
        #expect(FileManager.default.fileExists(atPath: root.path))
        await library.cleanUpAtLaunch()
        #expect(!FileManager.default.fileExists(atPath: root.path))

        _ = try uploads.copies(of: [source])
        await library.removeAll()
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("Turning the feature off keeps spaces: the library only changes on explicit removal")
    func keepsSpacesUntilRemoved() {
        let state = MemoryState()
        let (library, _, _) = makeLibrary(state)
        let space = library.add(WebSpaceCatalog.suggestion(id: "linkedin")!)
        let (reloaded, _, stores) = makeLibrary(state)
        #expect(reloaded.spaces == [space])
        #expect(stores.removed.isEmpty)
    }

    @Test("Allowing a host persists it on that space only")
    func allowHost() {
        let state = MemoryState()
        let (library, _, _) = makeLibrary(state)
        let a = library.add(WebSpaceCatalog.suggestion(id: "pinterest")!)
        let b = library.add(WebSpaceCatalog.suggestion(id: "reddit")!)
        library.allow(host: "Pinterest.FR", in: a.id)
        #expect(library.space(id: a.id)!.allows(host: "fr.pinterest.fr"))
        #expect(!library.space(id: b.id)!.allows(host: "pinterest.fr"))
        #expect(state.state.spaces.first?.allowedHosts.contains("pinterest.fr") == true)
    }

    @Test("Session-time preference and introductions persist")
    func preferencesPersist() {
        let state = MemoryState()
        let (library, _, _) = makeLibrary(state)
        let space = library.add(WebSpaceCatalog.suggestion(id: "twitch")!)
        #expect(library.showsSessionTime)
        library.showsSessionTime = false
        library.markIntroduced(space.id)
        let (reloaded, _, _) = makeLibrary(state)
        #expect(!reloaded.showsSessionTime)
        #expect(!reloaded.needsIntroduction(space.id))
        #expect(state.state.format == "gwydion-web-spaces/v1")
    }

    @Test("Session minutes count whole minutes from Gwydion's clock")
    func sessionMinutes() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(WebSpaceSessionTime.minutes(since: start, now: start.addingTimeInterval(59)) == 0)
        #expect(WebSpaceSessionTime.minutes(since: start, now: start.addingTimeInterval(12 * 60 + 5)) == 12)
        #expect(WebSpaceSessionTime.minutes(since: start, now: start.addingTimeInterval(-30)) == 0)
    }

    @Test("Unreadable saved state is backed up, not overwritten silently")
    func unreadableStateBackedUp() throws {
        let suite = "gwydion.webspaces.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: "webSpaces.library")
        let persistence = UserDefaultsWebSpaceState(defaults: defaults)
        #expect(persistence.load() == WebSpaceLibraryState())
        #expect(defaults.data(forKey: "webSpaces.library.unreadable") == Data("not json".utf8))
        let space = WebSpaceCatalog.suggestion(id: "x")!.makeSpace()
        persistence.save(WebSpaceLibraryState(spaces: [space]))
        #expect(persistence.load().spaces == [space])
    }
}

@Suite("Web space upload copies")
struct WebSpaceUploadsTests {
    @Test("Two picked files with the same name are both copied, under their own names")
    func sameNameBothCopied() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("gwydion-tests-uploads-\(UUID().uuidString)")
        let sources = fm.temporaryDirectory.appendingPathComponent("gwydion-tests-sources-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: sources) }
        let a = sources.appendingPathComponent("a/photo.jpg"), b = sources.appendingPathComponent("b/photo.jpg")
        for (file, text) in [(a, "first"), (b, "second")] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let uploads = WebSpaceUploads(root: root)
        let copies = try uploads.copies(of: [a, b])
        #expect(copies.count == 2)
        #expect(copies.map(\.lastPathComponent) == ["photo.jpg", "photo.jpg"])
        #expect(copies[0] != copies[1])
        #expect(try String(contentsOf: copies[0], encoding: .utf8) == "first")
        #expect(try String(contentsOf: copies[1], encoding: .utf8) == "second")
        #expect(copies.allSatisfy { $0.path.hasPrefix(root.path) })
        uploads.clear()
        #expect(!fm.fileExists(atPath: root.path))
    }

    @Test("A failed copy leaves nothing behind")
    func failedCopyCleansUp() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("gwydion-tests-uploads-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let source = fm.temporaryDirectory.appendingPathComponent("gwydion-upload-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: source)
        defer { try? fm.removeItem(at: source) }
        let missing = fm.temporaryDirectory.appendingPathComponent("gwydion-missing-\(UUID().uuidString)")
        #expect(throws: (any Error).self) { try WebSpaceUploads(root: root).copies(of: [source, missing]) }
        let left = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        #expect(left.isEmpty)
    }
}
