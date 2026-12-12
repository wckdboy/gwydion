import Foundation
import Testing
import GwydionCore
import GwydionNetworking
import GwydionStorage
@testable import GwydionFeatures

/// App Shortcuts and Spotlight results (issue #54): where each route lands for the library's current state.
@Suite("App routes")
struct AppRouteTests {
    private func context(
        sources: Bool = true,
        items: Bool = true,
        nextUnread: String? = nil,
        bookmarks: Set<String> = []
    ) -> AppRouteContext {
        AppRouteContext(hasSources: sources, hasItemsForNewEdition: items, nextUnreadItemID: nextUnread, bookmarkIDs: bookmarks)
    }

    private func resolve(_ route: AppRoute, _ context: AppRouteContext) -> AppDestination {
        AppRouteResolver.destination(for: route, in: context)
    }

    @Test("Start today's edition begins one only when nothing is left to read")
    func startEdition() {
        #expect(resolve(.startEdition, context()) == .today(startsEdition: true, openItemID: nil))
        // An active edition with unread items is never replaced (finite, frozen editions).
        #expect(resolve(.startEdition, context(nextUnread: "i2")) == .today(startsEdition: false, openItemID: nil))
        // No sources (onboarding), no items yet, or nothing new or unread (caught up): just Today.
        #expect(resolve(.startEdition, context(sources: false, items: false)) == .today(startsEdition: false, openItemID: nil))
        #expect(resolve(.startEdition, context(items: false)) == .today(startsEdition: false, openItemID: nil))
    }

    @Test("Continue reading opens the next unread item, or Today when there is none, without starting an edition")
    func continueReading() {
        #expect(resolve(.continueReading, context(nextUnread: "i7")) == .today(startsEdition: false, openItemID: "i7"))
        #expect(resolve(.continueReading, context()) == .today(startsEdition: false, openItemID: nil))
    }

    @Test("Saved opens the item only if it still exists")
    func saved() {
        #expect(resolve(.saved(bookmarkID: nil), context()) == .saved(bookmarkID: nil))
        #expect(resolve(.saved(bookmarkID: "bm_1"), context(bookmarks: ["bm_1"])) == .saved(bookmarkID: "bm_1"))
        #expect(resolve(.saved(bookmarkID: "bm_gone"), context(bookmarks: ["bm_1"])) == .saved(bookmarkID: nil))
    }

    @Test("Search and Add Source carry trimmed, bounded text; Add Source only prefills")
    func textRoutes() {
        #expect(resolve(.search(query: "  swift concurrency \n"), context()) == .search(query: "swift concurrency"))
        #expect(resolve(.addSource(address: " https://example.com/feed.xml "), context()) == .addSource(address: "https://example.com/feed.xml"))
        let long = String(repeating: "a", count: 5000)
        #expect(resolve(.search(query: long), context()) == .search(query: String(repeating: "a", count: AppRoute.maximumTextLength)))
    }

    @Test("A Spotlight result opens its saved item; a missing id opens Saved")
    func spotlight() {
        #expect(AppRoute.spotlightResult(identifier: "bm_1") == .saved(bookmarkID: "bm_1"))
        #expect(AppRoute.spotlightResult(identifier: " ") == .saved(bookmarkID: nil))
        #expect(AppRoute.spotlightResult(identifier: nil) == .saved(bookmarkID: nil))
    }

    @Test("The router hands each route over once, even the same route twice in a row")
    @MainActor
    func router() {
        let router = AppRouter()
        #expect(router.take() == nil)
        router.open(.continueReading)
        let first = router.pending
        router.open(.continueReading)
        #expect(router.pending != first)
        #expect(router.take() == .continueReading)
        #expect(router.take() == nil)
    }
}

@Suite("App routes in the app model", .serialized)
@MainActor
struct AppRouteModelTests {
    private struct NoHTTP: HTTPClient {
        func perform(_ request: HTTPRequest) async throws -> HTTPResponse { throw GwydionError.offline }
    }

    @Test("Start today's edition with everything read opens Today without creating an empty edition")
    func noEmptyEdition() async throws {
        let preferences = ReadingPreferences(defaults: UserDefaults(suiteName: "gwydion.tests.routes.\(UUID().uuidString)")!)
        let model = AppModel(store: try await GwydionStore.openInMemory(), httpClient: NoHTTP(), preferences: preferences)
        await model.loadDemo()
        // Unread demo items: the shortcut may start an edition.
        #expect(await model.routeContext().hasItemsForNewEdition)

        await model.startNewEdition()
        let edition = try #require(model.edition)
        for entry in edition.visibleEntries {
            await model.setState(.read, itemID: entry.itemID)
        }
        let context = await model.routeContext()
        #expect(context.nextUnreadItemID == nil)
        #expect(!context.hasItemsForNewEdition)
        #expect(AppRouteResolver.destination(for: .startEdition, in: context) == .today(startsEdition: false, openItemID: nil))
        // The dry run saved nothing: the finished edition is still the latest one.
        #expect(model.edition?.edition.id == edition.edition.id)
    }
}
