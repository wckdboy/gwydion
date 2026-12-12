import Foundation
import GwydionCore
import Observation

/// Where an App Shortcut, Siri or a Spotlight result asks the app to go (issue #54). Routes only open screens;
/// none of them subscribes, deletes or marks anything on its own.
public enum AppRoute: Equatable, Sendable {
    /// "Start today's edition": begins one only when there is no active edition left to read.
    case startEdition
    /// "Continue reading": the next unread item of the active edition.
    case continueReading
    /// "Open Saved", or a Spotlight result for one saved item.
    case saved(bookmarkID: String?)
    /// "Search Gwydion" with what to look for.
    case search(query: String)
    /// "Add a source": the Add Source sheet, prefilled. The user still confirms; nothing is subscribed silently.
    case addSource(address: String)

    /// Longest search text or address a route carries (anything longer is cut).
    static let maximumTextLength = 2048

    /// A tapped Spotlight result (`CSSearchableItemActivityIdentifier`); an unknown or missing id opens Saved.
    public static func spotlightResult(identifier: String?) -> AppRoute {
        let id = identifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .saved(bookmarkID: id?.isEmpty == false ? id : nil)
    }
}

/// What the library looks like when a route arrives: the inputs the route decision needs.
struct AppRouteContext: Equatable, Sendable {
    var hasSources: Bool
    /// A new edition started now would show something: new arrivals, or unread items not yet read or skipped.
    var hasItemsForNewEdition: Bool
    /// The active (not completed) edition's next unread item, if any.
    var nextUnreadItemID: String?
    /// An edition exists and is still active with unread items.
    var hasActiveEditionToRead: Bool { nextUnreadItemID != nil }
    var bookmarkIDs: Set<String>
}

/// The screen a route resolves to.
enum AppDestination: Equatable, Sendable {
    /// Today; `startsEdition` begins a new edition first, `openItemID` opens that item in the reader.
    case today(startsEdition: Bool, openItemID: String?)
    case saved(bookmarkID: String?)
    case search(query: String)
    case addSource(address: String)
}

enum AppRouteResolver {
    static func destination(for route: AppRoute, in context: AppRouteContext) -> AppDestination {
        switch route {
        case .startEdition:
            // Never replaces an edition the user is still reading (a frozen snapshot, AGENTS.md), and never starts
            // an empty one: with nothing new or unread, Today shows its own state (onboarding, "No items yet", or
            // caught up) instead.
            let starts = context.hasSources && context.hasItemsForNewEdition && !context.hasActiveEditionToRead
            return .today(startsEdition: starts, openItemID: nil)
        case .continueReading:
            // Nothing left to read: Today, where starting the next edition stays the user's choice.
            return .today(startsEdition: false, openItemID: context.nextUnreadItemID)
        case let .saved(bookmarkID):
            return .saved(bookmarkID: bookmarkID.flatMap { context.bookmarkIDs.contains($0) ? $0 : nil })
        case let .search(query):
            return .search(query: clean(query))
        case let .addSource(address):
            return .addSource(address: clean(address))
        }
    }

    private static func clean(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(AppRoute.maximumTextLength))
    }
}

/// Hands routes from App Intents and Spotlight to the window. Created by the app before the library opens, so a
/// route that arrives during launch waits here until `RootView` can show it.
@MainActor
@Observable
public final class AppRouter {
    /// A route and a unique id, so asking for the same place twice still triggers.
    struct Pending: Equatable {
        let id = UUID()
        let route: AppRoute
    }

    private(set) var pending: Pending?

    public init() {}

    public func open(_ route: AppRoute) {
        pending = Pending(route: route)
    }

    /// The waiting route, once; `nil` when there is none.
    func take() -> AppRoute? {
        defer { pending = nil }
        return pending?.route
    }
}

extension AppModel {
    /// The library as a route sees it. Asks the edition engine whether a new edition would have anything to show
    /// (a dry run; nothing is saved), so it is async.
    func routeContext() async -> AppRouteContext {
        let nextUnreadItemID: String? = {
            guard let edition, edition.edition.status == .active else { return nil }
            return edition.visibleEntries.first { $0.completionState == .unread }?.itemID
        }()
        // Only worth asking when the shortcut could start one.
        let hasItemsForNewEdition = !sources.isEmpty && nextUnreadItemID == nil
            ? ((try? await engine.newEditionWouldShowEntries(policy: preferences.editionPolicy)) ?? false)
            : !allItems.isEmpty
        return AppRouteContext(
            hasSources: !sources.isEmpty,
            hasItemsForNewEdition: hasItemsForNewEdition,
            nextUnreadItemID: nextUnreadItemID,
            bookmarkIDs: Set(bookmarks.map(\.id))
        )
    }
}
