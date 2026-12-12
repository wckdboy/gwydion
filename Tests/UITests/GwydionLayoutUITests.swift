import XCTest

/// Layout and keyboard checks (issue #41): the iPad sidebar round trip (#38). Synthetic demo data, no network.
final class GwydionLayoutUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// #38: in iPad portrait, showing and hiding the tab view's sidebar must leave each tab's navigation bar
    /// (title, Layout, Refresh) below the floating tab bar, not under it.
    @MainActor
    func testIPadSidebarRoundTripKeepsToolbarsBelowTabBar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad layout only")
        XCUIDevice.shared.orientation = .portrait
        launchWithDemo()
        app.buttons["Begin edition"].tap()
        XCTAssertTrue(label("Edition progress: 0 of 6 handled").waitForExistence(timeout: 10))

        let refresh = app.buttons["Refresh"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        assertBelowTabBar(refresh, "Today's Refresh before the sidebar round trip")
        for _ in 0..<2 {
            showAndHideSidebar()
            assertBelowTabBar(refresh, "Today's Refresh after the sidebar round trip")
            assertBelowTabBar(app.navigationBars["Today"], "Today's navigation bar after the sidebar round trip")
        }
        snapshot("30-today-after-sidebar")

        // The same holds for the other list-and-detail tab with a toolbar.
        app.buttons["Saved"].firstMatch.tap()
        let export = app.buttons["Export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        showAndHideSidebar()
        assertBelowTabBar(export, "Saved's Export after the sidebar round trip")
    }

    /// ⌘, opens Settings from every tab (not only Sources), and ⌘1–⌘4 switch tabs, with a hardware keyboard.
    /// iPad only: app commands live in the menu bar, which iPhone does not have.
    @MainActor
    func testKeyboardOpensSettingsFromAnyTabAndSwitchesTabs() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Menu-bar commands are iPad and Mac only")
        launchWithDemo()
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 5))
        // The simulator drops the first synthesized hardware-key event after launch (it attaches the keyboard),
        // so send a harmless one first: ⌘1 while Today is already showing.
        app.typeKey("1", modifierFlags: .command)

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "⌘, did not open Settings from Today")
        snapshot("33-settings-from-today")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(waitForDisappearance(settings), "Settings did not close")

        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["Saved"].waitForExistence(timeout: 5), "⌘3 did not switch to Saved")
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "⌘, did not open Settings from Saved")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(waitForDisappearance(settings), "Settings did not close")

        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Systems & Compilers Dispatch (Demo)"].waitForExistence(timeout: 5), "⌘2 did not switch to Sources")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Begin edition"].waitForExistence(timeout: 5), "⌘1 did not switch back to Today")

        // While another sheet is up (Add source), ⌘, and ⌘1–⌘4 are withdrawn: Settings must not open behind it or
        // pop up later, and the tab must not change underneath.
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Systems & Compilers Dispatch (Demo)"].waitForExistence(timeout: 5))
        app.buttons["Add"].firstMatch.tap()
        let addSource = app.buttons["add-source"].firstMatch
        XCTAssertTrue(addSource.waitForExistence(timeout: 5))
        addSource.tap()
        let address = app.textFields["source-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertFalse(settings.waitForExistence(timeout: 2), "⌘, opened Settings while Add source was open")
        XCTAssertTrue(address.exists, "A command dismissed or covered Add source")
        snapshot("34-add-source-commands-withdrawn")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitForDisappearance(address), "Add source did not close")
        XCTAssertFalse(settings.waitForExistence(timeout: 2), "Settings appeared after Add source closed (stuck request)")
        XCTAssertTrue(app.staticTexts["Systems & Compilers Dispatch (Demo)"].exists, "⌘1 switched tabs behind the sheet")
        // …and they come back once the sheet is gone.
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "⌘, did not work again after Add source closed")
        // Settings itself is a modal: ⌘3 must not switch tabs behind it.
        app.typeKey("3", modifierFlags: .command)
        XCTAssertFalse(app.navigationBars["Saved"].waitForExistence(timeout: 2), "⌘3 switched tabs behind Settings")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(waitForDisappearance(settings), "Settings did not close")
    }

    /// A size-class change keeps the open reader: compact pushes it, regular selects it beside the list, and
    /// going back does not drop it or bring back an older one. Needs a phone that is regular width in landscape
    /// (Pro Max / Plus sizes); skipped on others.
    @MainActor
    func testSizeClassChangeKeepsOpenReader() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Rotating an iPad keeps it regular width")
        XCUIDevice.shared.orientation = .portrait
        launchWithDemo()
        app.buttons["Begin edition"].tap()
        let entries = app.descendants(matching: .any).matching(identifier: "edition-entry")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 10))
        // Open the first entry and page to the second: with image cards the second card may not be laid out yet.
        entries.firstMatch.tap()
        let markRead = app.buttons["Mark read"].firstMatch
        XCTAssertTrue(markRead.waitForExistence(timeout: 5))
        let next = app.buttons["Next item"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        let position = app.navigationBars.staticTexts["2 of 6"]
        XCTAssertTrue(position.waitForExistence(timeout: 5), "The reader did not open the second entry")

        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        // Regular width shows the list beside the reader; a phone that stays compact keeps the reader pushed.
        let splitShown = app.staticTexts["Select an item to read"].waitForExistence(timeout: 2)
            || (entries.firstMatch.waitForExistence(timeout: 3) && markRead.exists)
        try XCTSkipUnless(splitShown, "This phone stays compact in landscape")
        XCTAssertFalse(app.staticTexts["Select an item to read"].exists, "Going regular dropped the open reader")
        XCTAssertTrue(markRead.exists, "Going regular dropped the open reader")
        XCTAssertTrue(position.exists, "Going regular opened a different item")
        snapshot("50-size-class-regular")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(markRead.waitForExistence(timeout: 5), "Going compact dropped the open reader")
        XCTAssertTrue(position.waitForExistence(timeout: 5), "Going compact opened a different item")
        snapshot("51-size-class-compact")
        // Back to the list: nothing stale is pushed again on the next change.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["Select an item to read"].waitForExistence(timeout: 5), "A closed reader came back in regular width")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 5))
        XCTAssertFalse(markRead.waitForExistence(timeout: 2), "A closed reader came back in compact width")
    }

    /// The largest accessibility text size: onboarding, the edition, the reader bar, Saved, Search and Settings
    /// keep their controls reachable (scrolling where needed): each checked control is hittable and lies inside
    /// the window, not clipped off screen. XCUITest cannot see truncation or mid-word breaks inside a label; the
    /// screenshots are reviewed for those.
    @MainActor
    func testAccessibilityTextSizeKeepsControlsReachable() throws {
        launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL", withDemo: false)
        snapshot("40-ax-onboarding")
        let demo = app.buttons["Explore with demo feeds"]
        scrollTo(demo)
        snapshot("40b-ax-onboarding-actions")
        demo.tap()

        let begin = app.buttons["Begin edition"]
        XCTAssertTrue(begin.waitForExistence(timeout: 10))
        scrollTo(begin)
        snapshot("41-ax-begin")
        begin.tap()
        let entry = app.descendants(matching: .any).matching(identifier: "edition-entry").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        snapshot("42-ax-edition")
        scrollTo(entry)
        snapshot("42b-ax-card")
        entry.tap()

        let markRead = app.buttons["Mark read"].firstMatch
        XCTAssertTrue(markRead.waitForExistence(timeout: 5), "The reader's Mark read is missing at accessibility sizes")
        XCTAssertTrue(markRead.isHittable, "The reader's Mark read is not reachable at accessibility sizes")
        assertInsideWindow(markRead, "The reader's Mark read")
        XCTAssertTrue(app.buttons["Save"].firstMatch.isHittable, "The reader's Save is not reachable at accessibility sizes")
        snapshot("43-ax-reader")
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }

        tab("Saved").tap()
        XCTAssertTrue(label("Nothing saved yet").waitForExistence(timeout: 5))
        snapshot("44-ax-saved-empty")
        tab("Sources").tap()
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5))
        snapshot("46-ax-sources")
        let settings = app.buttons["Settings"].firstMatch
        if !settings.waitForExistence(timeout: 3) {
            app.navigationBars.buttons["More"].firstMatch.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5))
        for title in ["Items per edition", "Reading window"] {
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings row missing: \(title)")
            assertInsideWindow(row, "Settings row \(title)")
        }
        snapshot("47-ax-settings")
        let filters = app.buttons["settings-filters"].firstMatch
        scrollTo(filters)
        filters.tap()
        XCTAssertTrue(app.navigationBars["Filters"].waitForExistence(timeout: 5))
        snapshot("48-ax-filters")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].firstMatch.tap()

        tab("Search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // At accessibility sizes the field sits in an always-visible drawer: reachable without pulling down.
        XCTAssertTrue(field.isHittable, "The search field is not visible at accessibility sizes")
        assertInsideWindow(field, "Search field")
        snapshot("45-ax-search-empty")
        field.tap()
        field.typeText("zzzz")
        XCTAssertTrue(label("No results for “zzzz”").waitForExistence(timeout: 5), "No-results state missing")
        snapshot("45b-ax-search-none")
    }

    @MainActor
    private func showAndHideSidebar() {
        let show = app.buttons["ToggleSideBar"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5), "No sidebar toggle in the tab bar")
        show.tap()
        let hide = app.buttons["ToggleSidebar"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "The sidebar did not open")
        hide.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 5), "The sidebar did not close")
        // Let the tab bar's return animation settle before measuring.
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: show)
        _ = XCTWaiter().wait(for: [settled], timeout: 3)
    }

    /// The element's frame lies inside the window (not clipped off either edge).
    @MainActor
    private func assertInsideWindow(_ element: XCUIElement, _ message: String) {
        let window = app.windows.firstMatch.frame
        let frame = element.frame
        XCTAssertGreaterThanOrEqual(frame.minX, window.minX - 0.5, "\(message) starts left of the window")
        XCTAssertLessThanOrEqual(frame.maxX, window.maxX + 0.5, "\(message) runs past the window's right edge")
        XCTAssertGreaterThan(frame.width, 0, "\(message) has no width")
    }

    @MainActor
    private func assertBelowTabBar(_ element: XCUIElement, _ message: String) {
        let tabBarBottom = app.buttons["ToggleSideBar"].firstMatch.frame.maxY
        XCTAssertTrue(element.waitForExistence(timeout: 5), message)
        XCTAssertGreaterThanOrEqual(element.frame.minY, tabBarBottom, message)
    }

    // MARK: Helpers

    @MainActor
    private func launchWithDemo() {
        launch(textSize: nil, withDemo: true)
    }

    @MainActor
    private func launch(textSize: String?, withDemo: Bool) {
        app = XCUIApplication()
        var arguments = ["--uitesting"]
        if let appearance = ProcessInfo.processInfo.environment["GWYDION_APPEARANCE"], !appearance.isEmpty {
            arguments += ["-app.appearance", appearance]
        }
        if let size = textSize ?? ProcessInfo.processInfo.environment["GWYDION_TEXT_SIZE"], !size.isEmpty {
            arguments += ["-UIPreferredContentSizeCategoryName", size]
        }
        app.launchArguments = arguments
        app.launch()
        guard withDemo else { return }
        let demo = app.buttons["Explore with demo feeds"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        XCTAssertTrue(app.buttons["Begin edition"].waitForExistence(timeout: 10))
    }

    @MainActor
    /// Scrolls up in the column that holds `element` (on iPad the list and reader sit side by side, so a swipe in
    /// the middle of the screen would scroll the reader).
    private func scrollTo(_ element: XCUIElement) {
        var attempts = 0
        while !(element.exists && element.isHittable), attempts < 10 {
            let window = app.windows.firstMatch.frame
            let x = element.exists ? min(max(element.frame.midX, window.minX + 40), window.maxX - 40) : window.midX
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: window.height * 0.7))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -window.height * 0.35)))
            attempts += 1
        }
        XCTAssertTrue(element.isHittable, "Not reachable: \(element)")
    }

    /// A tab-bar button. At accessibility sizes the iPhone tab bar collapses while scrolling, so scroll back up to
    /// expand it first.
    @MainActor
    private func tab(_ name: String) -> XCUIElement {
        // iPad: the floating top tab bar's buttons.
        guard UIDevice.current.userInterfaceIdiom == .phone else { return app.buttons[name].firstMatch }
        let inTabBar = app.tabBars.buttons[name]
        var attempts = 0
        while !(inTabBar.exists && inTabBar.isHittable), attempts < 4 {
            app.swipeDown()
            attempts += 1
        }
        XCTAssertTrue(inTabBar.isHittable, "Tab not reachable: \(name)")
        return inTabBar
    }

    @MainActor
    private func waitForDisappearance(_ element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: 5) == .completed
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
            let size = ProcessInfo.processInfo.environment["GWYDION_TEXT_SIZE"].map { $0.isEmpty ? "" : "-ax" } ?? ""
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(appearance)\(size)-\(name).png")
            try? shot.pngRepresentation.write(to: url)
        }
    }
}
