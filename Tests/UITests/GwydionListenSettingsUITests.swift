import XCTest

/// Issue #54: the reader's Listen controls (on-device speech runs in the simulator) and the new Settings toggles.
/// Uses the same `GWYDION_SCREENSHOT_DIR` / `GWYDION_APPEARANCE` switches as the smoke test.
final class GwydionListenSettingsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Listen appears in the reader, shows the now-playing strip, pauses and resumes, skips a paragraph and stops.
    @MainActor
    func testListenControls() throws {
        launchDemoEdition()
        let entries = app.descendants(matching: .any).matching(identifier: "edition-entry")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 10))
        entries.firstMatch.tap()

        let listen = hittable("listen-button")
        XCTAssertEqual(listen.label, "Listen")
        snapshot("40-listen-button")
        listen.tap()

        let strip = app.descendants(matching: .any)["listen-strip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 5), "The now-playing strip did not appear")
        let playPause = app.buttons["listen-play-pause"].firstMatch
        XCTAssertTrue(waitForLabel(playPause, "Pause"), "Listen did not start playing")
        XCTAssertEqual(hittable("listen-button").label, "Stop listening")

        // Pause and resume.
        playPause.tap()
        XCTAssertTrue(waitForLabel(playPause, "Play"), "Pause did not pause")
        let position = app.descendants(matching: .any)["listen-position"].firstMatch
        let pausedAt = position.value as? String
        XCTAssertTrue(pausedAt?.hasPrefix("Paused") == true, "Position should say paused: \(pausedAt ?? "nil")")
        snapshot("41-listen-strip-paused")
        playPause.tap()
        XCTAssertTrue(waitForLabel(playPause, "Pause"), "Play did not resume")

        // Next paragraph moves on and keeps playing.
        playPause.tap()
        XCTAssertTrue(waitForLabel(playPause, "Play"))
        let before = position.value as? String
        app.buttons["listen-forward"].firstMatch.tap()
        XCTAssertTrue(waitForLabel(playPause, "Pause"), "Skipping should play")
        XCTAssertNotEqual(position.value as? String, before, "Skipping did not move to the next paragraph")
        XCTAssertTrue(app.buttons["listen-back"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["listen-speed"].firstMatch.exists || app.descendants(matching: .any)["listen-speed"].firstMatch.exists)
        snapshot("42-listen-strip-playing")

        // Stop hides the strip and the button offers Listen again.
        app.buttons["listen-stop"].firstMatch.tap()
        XCTAssertTrue(waitForDisappearance(strip), "Stop did not hide the strip")
        XCTAssertEqual(hittable("listen-button").label, "Listen")

        // iPhone: leaving the reader while listening moves the controls into the tab bar's accessory.
        if UIDevice.current.userInterfaceIdiom == .phone {
            hittable("listen-button").tap()
            XCTAssertTrue(strip.waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let accessory = app.descendants(matching: .any)["listen-accessory"].firstMatch
            XCTAssertTrue(accessory.waitForExistence(timeout: 5), "Listen controls missing outside the reader")
            snapshot("43-listen-accessory")
            app.buttons["listen-accessory-stop"].firstMatch.tap()
            XCTAssertTrue(waitForDisappearance(accessory), "Stop in the accessory did not stop Listen")
            // With Listen stopped, the edition strip is back.
            XCTAssertTrue(app.buttons["edition-accessory"].firstMatch.waitForExistence(timeout: 5))
        }
    }

    /// The reader scrolled to its end while Listen plays: the last of the article clears the now-playing strip, and
    /// the strip clears the bottom toolbar (iPhone and iPad).
    @MainActor
    func testListenStripLeavesArticleEndClear() throws {
        launchDemoEdition()
        let entries = app.descendants(matching: .any).matching(identifier: "edition-entry")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 10))
        entries.firstMatch.tap()
        hittable("listen-button").tap()
        let strip = app.descendants(matching: .any)["listen-strip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(app.buttons["listen-play-pause"].firstMatch, "Pause"), "Listen did not start playing")

        // Part way down, the text runs under the strip the way it runs under the toolbar (behind a soft edge).
        app.swipeUp(velocity: .slow)
        snapshot("47-listen-strip-mid-article")
        // Scroll to the very end of the article.
        let original = app.buttons.matching(NSPredicate(format: "label == %@", "Open original"))
        for _ in 0..<12 { app.swipeUp(velocity: .fast) }
        let last = try XCTUnwrap(original.allElementsBoundByIndex.first { $0.exists && $0.isHittable }, "Open original is not reachable above the strip")
        snapshot("46-listen-strip-article-end")

        XCTAssertLessThanOrEqual(last.frame.maxY, strip.frame.minY + 1, "The end of the article sits under the Listen strip")
        // The strip sits above the bottom toolbar, never on it.
        let save = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Save", "Saved"))
            .allElementsBoundByIndex.first { $0.exists && $0.isHittable && $0.frame.minY > strip.frame.midY }
        if let save {
            XCTAssertLessThanOrEqual(strip.frame.maxY, save.frame.minY + 1, "The Listen strip overlaps the bottom toolbar")
        }
        app.buttons["listen-stop"].firstMatch.tap()
    }

    /// "Refresh in the background" and "Show saved items in Spotlight" are on by default and can be switched.
    @MainActor
    func testRefreshAndSpotlightToggles() throws {
        launchDemoEdition(beginsEdition: false)
        openSettings()
        let background = app.switches["settings-background-refresh"]
        scrollTo(background)
        XCTAssertEqual(background.value as? String, "1", "Background refresh must be on by default")
        let spotlight = app.switches["settings-spotlight"]
        scrollTo(spotlight)
        XCTAssertEqual(spotlight.value as? String, "1", "Spotlight must be on by default")
        snapshot("44-settings-refresh-spotlight")

        flip(background)
        XCTAssertTrue(waitForValue(background, "0"), "Background refresh did not switch off")
        flip(spotlight)
        XCTAssertTrue(waitForValue(spotlight, "0"), "Spotlight did not switch off")
        snapshot("45-settings-refresh-spotlight-off")

        // The choice persists while the app runs: close and reopen Settings.
        app.buttons["Done"].firstMatch.tap()
        openSettings()
        scrollTo(background)
        XCTAssertEqual(background.value as? String, "0")
        XCTAssertEqual(spotlight.value as? String, "0")
        flip(background)
        flip(spotlight)
        XCTAssertTrue(waitForValue(background, "1"))
        XCTAssertTrue(waitForValue(spotlight, "1"))
    }

    // MARK: Helpers

    @MainActor
    private func launchDemoEdition(beginsEdition: Bool = true) {
        app = XCUIApplication()
        var arguments = ["--uitesting"]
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
        if beginsEdition { begin.tap() }
    }

    /// The reader pages lazily, so neighbouring pages exist too; act on the one on screen.
    @MainActor
    private func hittable(_ identifier: String, timeout: TimeInterval = 8) -> XCUIElement {
        let query = app.descendants(matching: .any).matching(identifier: identifier)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let element = query.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                return element
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("No hittable element \(identifier)")
        return query.firstMatch
    }

    @MainActor
    private func openSettings() {
        tab("Sources").tap()
        let settings = app.buttons["Settings"].firstMatch
        if !settings.waitForExistence(timeout: 3) {
            app.navigationBars.buttons["More"].firstMatch.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
    }

    @MainActor
    private func flip(_ toggle: XCUIElement) {
        let inner = toggle.switches.firstMatch
        if inner.exists, inner.isHittable {
            inner.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
    }

    @MainActor
    private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func waitForLabel(_ element: XCUIElement, _ label: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func waitForDisappearance(_ element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement) {
        var attempts = 0
        while !(element.exists && element.isHittable), attempts < 10 {
            app.swipeUp()
            attempts += 1
        }
        XCTAssertTrue(element.isHittable, "Not reachable: \(element)")
    }

    @MainActor
    private func tab(_ name: String) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[name]
        if !inTabBar.exists, UIDevice.current.userInterfaceIdiom == .phone {
            let collapsed = app.tabBars.buttons.firstMatch
            if collapsed.exists {
                collapsed.tap()
                _ = inTabBar.waitForExistence(timeout: 3)
            }
        }
        return inTabBar.exists ? inTabBar : app.buttons[name].firstMatch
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
