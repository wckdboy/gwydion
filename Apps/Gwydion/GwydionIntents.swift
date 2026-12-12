import AppIntents
import Foundation
import GwydionFeatures

// App Shortcuts (issue #54). Each intent only opens the app at the right place through `AppRouter`; the window
// decides what that means for the current library (`AppRouteResolver`). None of them reads or changes data in the
// background, and "Add a source" opens the Add Source sheet prefilled rather than subscribing.

struct StartEditionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Today’s Edition"
    static let description = IntentDescription("Opens Today and begins a new edition if you have none to read.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Dependency private var router: AppRouter

    @MainActor
    func perform() async throws -> some IntentResult {
        router.open(.startEdition)
        return .result()
    }
}

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Opens the next unread item in today’s edition.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Dependency private var router: AppRouter

    @MainActor
    func perform() async throws -> some IntentResult {
        router.open(.continueReading)
        return .result()
    }
}

struct OpenSavedIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Saved"
    static let description = IntentDescription("Opens your saved items.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Dependency private var router: AppRouter

    @MainActor
    func perform() async throws -> some IntentResult {
        router.open(.saved(bookmarkID: nil))
        return .result()
    }
}

struct SearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Gwydion"
    static let description = IntentDescription("Searches the articles stored on this device.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Search For", requestValueDialog: "What do you want to search for?")
    var query: String

    @Dependency private var router: AppRouter

    static var parameterSummary: some ParameterSummary {
        Summary("Search Gwydion for \(\.$query)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        router.open(.search(query: query))
        return .result()
    }
}

struct AddSourceIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a Source"
    static let description = IntentDescription("Opens Add Source with the address filled in. You choose the feed before anything is added.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Address", requestValueDialog: "Which website or feed address?")
    var address: URL

    @Dependency private var router: AppRouter

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$address) to Gwydion")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        router.open(.addSource(address: address.absoluteString))
        return .result()
    }
}

struct GwydionShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartEditionIntent(),
            phrases: [
                "Start today’s edition in \(.applicationName)",
                "Begin my \(.applicationName) edition",
            ],
            shortTitle: "Start Edition",
            systemImageName: "book.pages"
        )
        AppShortcut(
            intent: ContinueReadingIntent(),
            phrases: [
                "Continue reading in \(.applicationName)",
                "Keep reading \(.applicationName)",
            ],
            shortTitle: "Continue Reading",
            systemImageName: "text.book.closed"
        )
        AppShortcut(
            intent: OpenSavedIntent(),
            phrases: [
                "Open saved items in \(.applicationName)",
                "Show my saved items in \(.applicationName)",
            ],
            shortTitle: "Open Saved",
            systemImageName: "bookmark"
        )
        AppShortcut(
            intent: SearchIntent(),
            phrases: [
                "Search \(.applicationName)",
                "Search in \(.applicationName)",
            ],
            shortTitle: "Search",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: AddSourceIntent(),
            phrases: [
                "Add a source to \(.applicationName)",
                "Add a feed to \(.applicationName)",
            ],
            shortTitle: "Add Source",
            systemImageName: "link.badge.plus"
        )
    }
}
