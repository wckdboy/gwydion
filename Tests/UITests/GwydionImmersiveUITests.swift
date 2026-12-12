import XCTest

/// Immersive mode and media (issue #44): open it from Today, page through the frozen demo edition, reach its end,
/// and open the full-screen image viewer. In-memory store (`--uitesting`), synthetic demo feeds whose images are
/// drawn on the device; no network. Uses the same `GWYDION_SCREENSHOT_DIR` / `GWYDION_APPEARANCE` switches as the
/// smoke test.
final class GwydionImmersiveUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Paging never handles an item: page past the first entry, handle the rest, and the end page says one is
    /// still unread. Going back to it and marking it read reaches "You're caught up with this edition."
    @MainActor
    func testImmersivePagesThroughTheEditionAndEnds() throws {
        launchDemoEdition()
        openImmersive()
        snapshot("20-immersive-first")
        XCTAssertTrue(label("1 of 6").waitForExistence(timeout: 5), "Immersive starts at the first unread entry")

        // Paging past an item leaves it unread.
        app.swipeUp()
        XCTAssertTrue(label("2 of 6").waitForExistence(timeout: 5), "Swiping up pages to the next entry")
        snapshot("21-immersive-portrait-image")

        // Handle entries 2…6 explicitly; each Mark read moves on to the next unread entry.
        for expected in 3...6 {
            tapHittable("immersive-mark-read")
            XCTAssertTrue(label("\(expected) of 6").waitForExistence(timeout: 5), "Mark read did not advance to \(expected)")
            if expected == 3 { snapshot("22-immersive-video") }
        }
        tapHittable("immersive-mark-read")

        // Entry 1 was only paged past, so the edition is not finished.
        let end = app.staticTexts["immersive-end"]
        XCTAssertTrue(end.waitForExistence(timeout: 5), "The end page did not appear")
        XCTAssertTrue(label("1 item is still unread.").exists, "The end page should say one entry is still unread")
        snapshot("23-immersive-end-unread")
        app.buttons["Go to first unread"].tap()
        XCTAssertTrue(label("1 of 6").waitForExistence(timeout: 5))
        tapHittable("immersive-mark-read")

        let complete = app.staticTexts["immersive-complete"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5), "Handling every entry did not reach the completion page")
        XCTAssertEqual(complete.label, "You're caught up with this edition.")
        snapshot("24-immersive-complete")

        // The completion page offers nothing more to read: Done returns to Today, where the edition is complete.
        let completion = app.descendants(matching: .any)["immersive-completion"]
        XCTAssertFalse(completion.buttons["Start another edition"].exists, "Immersive mode must not offer another edition")
        app.buttons["immersive-done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["edition-complete"].waitForExistence(timeout: 5))
    }

    /// Tapping a post's image opens the zoomable viewer with its alt text and gallery position; the demo video
    /// (poster only, on a reserved host) shows the calm "can't be played here" state, with Open original, instead of
    /// streaming.
    @MainActor
    func testImageViewerAndVideoPoster() throws {
        launchDemoEdition()
        openImmersive()

        tapHittable("immersive-image")
        let viewer = app.descendants(matching: .any)["media-viewer"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 5), "The image viewer did not open")
        XCTAssertTrue(label("1 of 2").waitForExistence(timeout: 5), "Gallery position missing")
        // The alt text is shown under the image and is the image's VoiceOver label.
        let described = viewer.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic illustration")).firstMatch
        XCTAssertTrue(described.waitForExistence(timeout: 5), "Alt text missing from the viewer")
        snapshot("25-viewer")
        app.swipeLeft()
        XCTAssertTrue(label("2 of 2").waitForExistence(timeout: 5), "Swiping did not page the gallery")
        app.buttons["media-viewer-close"].tap()
        XCTAssertFalse(viewer.waitForExistence(timeout: 2))

        // Third entry: the synthetic video. A tap never streams from the reserved demo host.
        app.buttons["immersive-next"].tap()
        XCTAssertTrue(label("2 of 6").waitForExistence(timeout: 5))
        app.buttons["immersive-next"].tap()
        XCTAssertTrue(label("3 of 6").waitForExistence(timeout: 5))
        tapHittable("media-play")
        XCTAssertTrue(app.descendants(matching: .any)["media-unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["media-open-original"].firstMatch.exists, "The unavailable state must offer the original")
        snapshot("26-video-unavailable")
        app.buttons["immersive-close"].tap()

        // The reader opens the same viewer from an article image.
        let entries = app.descendants(matching: .any).matching(identifier: "edition-entry")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 5))
        snapshot("27-cards-with-media")
        entries.firstMatch.tap()
        let readerImage = app.buttons["reader-image"].firstMatch
        XCTAssertTrue(readerImage.waitForExistence(timeout: 5), "Reader image missing")
        snapshot("28-reader-image")
        readerImage.tap()
        XCTAssertTrue(viewer.waitForExistence(timeout: 5), "The reader's image did not open the viewer")
        app.buttons["media-viewer-close"].tap()
    }

    /// At the largest accessibility text size the bottom panel never covers the top bar (close, position, up/down),
    /// on every page of the demo edition: image, portrait image, video and text-only posts.
    @MainActor
    func testPanelStaysBelowTopBarAtAccessibilitySizes() throws {
        launchDemoEdition(extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        openImmersive()
        let close = app.buttons["immersive-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        for index in 1...6 {
            XCTAssertTrue(label("\(index) of 6").waitForExistence(timeout: 5), "Did not reach page \(index)")
            let panel = app.descendants(matching: .any).matching(identifier: "immersive-panel")
                .allElementsBoundByIndex.first { $0.exists && $0.isHittable }
            let topBarBottom = max(close.frame.maxY, app.buttons["immersive-next"].frame.maxY)
            if let panel {
                XCTAssertGreaterThanOrEqual(panel.frame.minY, topBarBottom, "Page \(index): the panel covers the top bar")
            } else {
                XCTFail("Page \(index): no panel on screen")
            }
            if index == 1 || index == 3 { snapshot("29-immersive-ax-\(index)") }
            if index < 6 { app.buttons["immersive-next"].tap() }
        }
    }

    // MARK: Helpers

    @MainActor
    private func launchDemoEdition(extraArguments: [String] = []) {
        app = XCUIApplication()
        var arguments = ["--uitesting"] + extraArguments
        if let appearance = ProcessInfo.processInfo.environment["GWYDION_APPEARANCE"], !appearance.isEmpty {
            arguments += ["-app.appearance", appearance]
        }
        app.launchArguments = arguments
        app.launch()
        let demo = app.buttons["Explore with demo feeds"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        let begin = app.buttons["Begin edition"]
        XCTAssertTrue(begin.waitForExistence(timeout: 10))
        begin.tap()
        if extraArguments.isEmpty {
            XCTAssertTrue(label("Edition progress: 0 of 6 handled").waitForExistence(timeout: 10))
        }
    }

    @MainActor
    private func openImmersive() {
        let button = app.buttons["today-immersive"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Full screen button missing from Today's toolbar")
        button.tap()
        XCTAssertTrue(app.descendants(matching: .any)["immersive-page"].firstMatch.waitForExistence(timeout: 5), "Immersive mode did not open")
    }

    /// Lazy pages next to the visible one also exist; act on the one on screen.
    @MainActor
    private func tapHittable(_ identifier: String, timeout: TimeInterval = 5) {
        let query = app.descendants(matching: .any).matching(identifier: identifier)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let element = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                element.tap()
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("No hittable element \(identifier)")
    }

    @MainActor
    private func label(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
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
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(appearance)-\(name).png")
            try? shot.pngRepresentation.write(to: url)
        }
    }
}
