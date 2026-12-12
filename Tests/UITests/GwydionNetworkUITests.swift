import XCTest

/// Opt-in end-to-end check against a real public feed (network required), skipped by default so the gate stays
/// offline and deterministic. Run with `TEST_RUNNER_GWYDION_NETWORK_TESTS=1` (plus the usual
/// `TEST_RUNNER_GWYDION_SCREENSHOT_DIR`) to see real images in cards and the reader.
final class GwydionNetworkUITests: XCTestCase {
    private var app: XCUIApplication!

    /// BBC News publishes `media:thumbnail` images over https; any public feed with images would do.
    private static let feedURL = "https://feeds.bbci.co.uk/news/rss.xml"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GWYDION_NETWORK_TESTS"] == "1",
            "Network UI tests are opt-in (GWYDION_NETWORK_TESTS=1)."
        )
    }

    @MainActor
    func testRealFeedShowsImagesInCardsAndReader() throws {
        app = XCUIApplication()
        var arguments = ["--uitesting"]
        if let appearance = ProcessInfo.processInfo.environment["GWYDION_APPEARANCE"], !appearance.isEmpty {
            arguments += ["-app.appearance", appearance]
        }
        app.launchArguments = arguments
        app.launch()

        let addFeed = app.buttons["Add a feed or import OPML"]
        XCTAssertTrue(addFeed.waitForExistence(timeout: 15))
        addFeed.tap()
        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let addSource = app.buttons["add-source"].firstMatch
        XCTAssertTrue(addSource.waitForExistence(timeout: 5))
        addSource.tap()

        let field = app.textFields["source-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(Self.feedURL)
        app.buttons["Find"].tap()
        let candidate = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "feeds.bbci.co.uk")).firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 30), "The feed was not found")
        candidate.tap()

        let today = app.tabBars.buttons["Today"].exists ? app.tabBars.buttons["Today"] : app.buttons["Today"].firstMatch
        today.tap()
        let begin = app.buttons["Begin edition"]
        XCTAssertTrue(begin.waitForExistence(timeout: 60), "No items arrived from the feed")
        begin.tap()
        let entry = app.descendants(matching: .any).matching(identifier: "edition-entry").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15))
        // Give the pipeline a moment to fetch and decode the first images.
        sleep(6)
        snapshot("30-real-feed-cards")
        app.collectionViews.firstMatch.swipeUp()
        sleep(3)
        snapshot("31-real-feed-cards-scrolled")

        entry.tap()
        XCTAssertTrue(app.buttons["Mark read"].waitForExistence(timeout: 10))
        sleep(5)
        snapshot("32-real-feed-reader")
    }

    @MainActor
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["GWYDION_SCREENSHOT_DIR"], !dir.isEmpty {
            let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            let appearance = ProcessInfo.processInfo.environment["GWYDION_APPEARANCE"] ?? "default"
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(appearance)-\(name).png"))
        }
    }
}
