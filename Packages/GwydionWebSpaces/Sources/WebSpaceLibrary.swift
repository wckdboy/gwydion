import Foundation
import Observation

/// Deletes whole website data stores. Behind a protocol so the store lifecycle is testable without WebKit
/// (`WebKitDataStores` is the live implementation). Gwydion never reads a store's contents.
@MainActor
public protocol WebsiteDataStoreManaging: AnyObject {
    /// Deletes the persistent data store with this identifier. Every web view using it must be gone first.
    func removeStore(_ id: UUID) async throws
    /// Identifiers of every persistent data store the app has created.
    func allStoreIDs() async -> [UUID]
}

/// Saved state of the user's spaces (`gwydion-web-spaces/v1`). Kept on the device only; it holds no cookies,
/// tokens or page content, only each space's title, addresses and data-store identifier.
public struct WebSpaceLibraryState: Codable, Equatable, Sendable {
    public static let currentFormat = "gwydion-web-spaces/v1"

    public var format: String
    public var spaces: [WebSpace]
    /// Data stores that must still be deleted (a removal failed, or the app quit before it finished).
    public var pendingStoreRemovals: [UUID]
    /// Spaces whose honest-label introduction the user has dismissed.
    public var introducedSpaceIDs: [UUID]
    /// The calm "You've been here n min" note in a space's toolbar. The user can turn it off.
    public var showsSessionTime: Bool

    public init(
        spaces: [WebSpace] = [],
        pendingStoreRemovals: [UUID] = [],
        introducedSpaceIDs: [UUID] = [],
        showsSessionTime: Bool = true
    ) {
        self.format = Self.currentFormat
        self.spaces = spaces
        self.pendingStoreRemovals = pendingStoreRemovals
        self.introducedSpaceIDs = introducedSpaceIDs
        self.showsSessionTime = showsSessionTime
    }
}

/// Where the library state is kept.
@MainActor
public protocol WebSpaceStatePersisting: AnyObject {
    func load() -> WebSpaceLibraryState
    func save(_ state: WebSpaceLibraryState)
    /// State was ever saved here, readable or not. Without it no space was ever added, so no data store can exist,
    /// and launch skips asking WebKit (which would load it for people who never use web spaces).
    var hasSavedState: Bool { get }
}

public extension WebSpaceStatePersisting {
    var hasSavedState: Bool { true }
}

/// `UserDefaults` persistence (on-device app preferences, never synced by Gwydion).
@MainActor
public final class UserDefaultsWebSpaceState: WebSpaceStatePersisting {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "webSpaces.library") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> WebSpaceLibraryState {
        guard let data = defaults.data(forKey: key) else { return WebSpaceLibraryState() }
        if let state = try? JSONDecoder().decode(WebSpaceLibraryState.self, from: data) { return state }
        // Unreadable (corrupt, or written by a newer version): keep the raw bytes before anything overwrites them.
        defaults.set(data, forKey: key + ".unreadable")
        return WebSpaceLibraryState()
    }

    public func save(_ state: WebSpaceLibraryState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }

    public var hasSavedState: Bool {
        defaults.object(forKey: key) != nil || defaults.object(forKey: key + ".unreadable") != nil
    }
}

/// The user's web spaces and the lifecycle of their data stores (ADR-0006).
///
/// Store rules:
/// - Every space has its own data-store identifier; a new space always gets a new one.
/// - "Sign out and clear data" gives the space a new, empty store at once and deletes the old one once no web view
///   uses it any more. Removing a space deletes its store the same way.
/// - A store that could not be deleted yet stays in `pendingStoreRemovals` (saved) and is retried when its last
///   web view closes and on the next launch, so a crash or failure never leaves a signed-in store behind silently.
@MainActor
@Observable
public final class WebSpaceLibrary {
    public private(set) var spaces: [WebSpace]
    public private(set) var pendingStoreRemovals: [UUID]
    public var showsSessionTime: Bool {
        didSet { if showsSessionTime != oldValue { persist() } }
    }
    private var introducedSpaceIDs: [UUID]
    /// Website data stores found on the device at the last `refreshStoreInventory()`, owned by a space or not.
    private var storedStoreIDs: Set<UUID> = []
    public var storedDataStoreCount: Int { storedStoreIDs.count }
    /// Open web views per data store (main view and popups).
    private var activeViews: [UUID: Int] = [:]

    private let persistence: any WebSpaceStatePersisting
    private let dataStores: any WebsiteDataStoreManaging
    /// Temporary copies of uploaded files.
    public let uploads: WebSpaceUploads
    private let now: @Sendable () -> Date

    public init(
        persistence: any WebSpaceStatePersisting,
        dataStores: any WebsiteDataStoreManaging,
        uploads: WebSpaceUploads = WebSpaceUploads(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let state = persistence.load()
        self.persistence = persistence
        self.dataStores = dataStores
        self.uploads = uploads
        self.now = now
        spaces = state.spaces
        pendingStoreRemovals = state.pendingStoreRemovals
        introducedSpaceIDs = state.introducedSpaceIDs
        showsSessionTime = state.showsSessionTime
    }

    public func space(id: UUID) -> WebSpace? {
        spaces.first { $0.id == id }
    }

    // MARK: Adding and editing

    @discardableResult
    public func add(_ suggestion: WebSpaceSuggestion) -> WebSpace {
        insert(suggestion.makeSpace(now: now()))
    }

    /// Adds any HTTPS website as a custom space. The title defaults to the site's host.
    public func addCustom(address: String, title: String = "") -> Result<WebSpace, WebSpaceAddress.Failure> {
        switch WebSpaceAddress.validate(address) {
        case let .failure(failure):
            return .failure(failure)
        case let .success(url):
            let host = WebSpaceHosts.siteHost(of: url) ?? url.host(percentEncoded: false) ?? ""
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let space = WebSpace(title: trimmedTitle.isEmpty ? host : trimmedTitle, startURL: url, allowedHosts: [host], createdAt: now())
            return .success(insert(space))
        }
    }

    /// Lets one more website open inside a space (the user chose "Allow in this space").
    public func allow(host: String, in spaceID: UUID) {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        spaces[index].allowedHosts = WebSpaceHosts.normalized(spaces[index].allowedHosts + [host])
        persist()
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        spaces.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    public func needsIntroduction(_ spaceID: UUID) -> Bool {
        !introducedSpaceIDs.contains(spaceID)
    }

    public func markIntroduced(_ spaceID: UUID) {
        guard !introducedSpaceIDs.contains(spaceID) else { return }
        introducedSpaceIDs.append(spaceID)
        persist()
    }

    // MARK: Data stores

    /// "Sign out and clear data": the space keeps its place with a new, empty store; the old store is deleted once
    /// its web views are gone.
    public func signOut(spaceID: UUID) async {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        let old = spaces[index].dataStoreID
        spaces[index].dataStoreID = UUID()
        introducedSpaceIDs.removeAll { $0 == spaceID }
        queueRemoval(of: [old])
        await removePendingStores()
    }

    /// Removes a space and deletes its data store.
    public func remove(spaceID: UUID) async {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        let removed = spaces.remove(at: index)
        introducedSpaceIDs.removeAll { $0 == spaceID }
        queueRemoval(of: [removed.dataStoreID])
        await removePendingStores()
    }

    /// Removes every space and deletes every data store the app has created, including any left behind, and every
    /// temporary upload copy.
    public func removeAll() async {
        let known = spaces.map(\.dataStoreID)
        spaces.removeAll()
        introducedSpaceIDs.removeAll()
        uploads.clear()
        queueRemoval(of: known)
        queueRemoval(of: await dataStores.allStoreIDs())
        await removePendingStores()
        await refreshStoreInventory()
        forgetRemovalsOfMissingStores()
    }

    /// Retries deletions that did not finish.
    public func resumePendingRemovals() async {
        await removePendingStores()
    }

    /// Launch cleanup: deletes upload copies left by the last run, queues every data store that no space owns (for
    /// example when the saved spaces could not be read, which would otherwise leave a signed-in store with no way
    /// to delete it), and retries pending deletions. Runs even while the Web spaces switch is off.
    public func cleanUpAtLaunch() async {
        uploads.clear()
        guard persistence.hasSavedState else { return }
        let existing = await dataStores.allStoreIDs()
        // Read after the await: a space added meanwhile owns its store.
        let owned = Set(spaces.map(\.dataStoreID))
        let orphans = existing.filter { !owned.contains($0) && !pendingStoreRemovals.contains($0) && !isInUse(storeID: $0) }
        if !orphans.isEmpty { queueRemoval(of: orphans) }
        await removePendingStores()
        await refreshStoreInventory()
        forgetRemovalsOfMissingStores()
    }

    /// Re-reads which data stores exist, for `hasStoredData`.
    public func refreshStoreInventory() async {
        guard persistence.hasSavedState else {
            storedStoreIDs = []
            return
        }
        storedStoreIDs = Set(await dataStores.allStoreIDs())
    }

    /// There is something "Remove All Spaces" would delete: a space, or a data store on the device (even one no
    /// space owns any more).
    public var hasStoredData: Bool {
        !spaces.isEmpty || storedDataStoreCount > 0
    }

    /// A pending deletion of a store that does not exist (a space that was never opened has no store yet, and a
    /// failed deletion may have finished anyway) is dropped, so it is not retried forever. Uses the inventory just
    /// read by `refreshStoreInventory()`.
    private func forgetRemovalsOfMissingStores() {
        guard persistence.hasSavedState else { return }
        let before = pendingStoreRemovals
        pendingStoreRemovals.removeAll { !storedStoreIDs.contains($0) && !isInUse(storeID: $0) }
        if pendingStoreRemovals != before { persist() }
    }

    /// A web view using `storeID` was created.
    public func webViewOpened(storeID: UUID) {
        activeViews[storeID, default: 0] += 1
    }

    /// A web view using `storeID` was torn down. When it was the last one and the store is waiting to be deleted,
    /// the deletion runs now.
    public func webViewClosed(storeID: UUID) {
        guard let count = activeViews[storeID] else { return }
        if count <= 1 {
            activeViews[storeID] = nil
            if pendingStoreRemovals.contains(storeID) {
                Task { await removePendingStores() }
            }
        } else {
            activeViews[storeID] = count - 1
        }
    }

    public func isInUse(storeID: UUID) -> Bool {
        activeViews[storeID, default: 0] > 0
    }

    // MARK: Private

    private func insert(_ space: WebSpace) -> WebSpace {
        var space = space
        // Never reuse an identifier that is in use or waiting to be deleted.
        while spaces.contains(where: { $0.dataStoreID == space.dataStoreID }) || pendingStoreRemovals.contains(space.dataStoreID) {
            space.dataStoreID = UUID()
        }
        spaces.append(space)
        persist()
        return space
    }

    private func queueRemoval(of ids: [UUID]) {
        let inUseBySpaces = Set(spaces.map(\.dataStoreID))
        for id in ids where !pendingStoreRemovals.contains(id) && !inUseBySpaces.contains(id) {
            pendingStoreRemovals.append(id)
        }
        // Saved before deleting, so a crash part-way still deletes the store on the next launch.
        persist()
    }

    private func removePendingStores() async {
        for id in pendingStoreRemovals where !isInUse(storeID: id) {
            do {
                try await dataStores.removeStore(id)
                pendingStoreRemovals.removeAll { $0 == id }
                persist()
            } catch {
                // Kept in `pendingStoreRemovals`; retried when its views close and on the next launch.
            }
        }
    }

    private func persist() {
        persistence.save(WebSpaceLibraryState(
            spaces: spaces,
            pendingStoreRemovals: pendingStoreRemovals,
            introducedSpaceIDs: introducedSpaceIDs,
            showsSessionTime: showsSessionTime
        ))
    }
}

/// The calm session note: whole minutes spent in the open space, from a clock independent of the page.
public enum WebSpaceSessionTime {
    public static func minutes(since start: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(start) / 60))
    }
}
