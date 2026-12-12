import XCTest

/// Critical-path smoke test: demo onboarding → begin edition → read an item → skip the rest →
/// completion. Runs against an in-memory store (`--uitesting`) and synthetic demo feeds; no network.
/// Set `GWYDION_SCREENSHOT_DIR` (via `TEST_RUNNER_GWYDION_SCREENSHOT_DIR`) to save screenshots, and
/// `GWYDION_APPEARANCE` (`dark`, `light`, `system`) to pick the app appearance (default: the app's, dark), and
/// `GWYDION_TEXT_SIZE` (a content size category such as `UICTContentSizeCategoryAccessibilityXXXL`) to audit
/// Dynamic Type.
final class GwydionSmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testDemoEditionCanBeFinished() throws {
        app = XCUIApplication()
        app.launchArguments = launchArguments
        app.launch()

        let demo = app.buttons["Explore with demo feeds"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        snapshot("01-onboarding")
        demo.tap()

        let begin = app.buttons["Begin edition"]
        XCTAssertTrue(begin.waitForExistence(timeout: 10))
        begin.tap()

        let entries = app.descendants(matching: .any).matching(identifier: "edition-entry")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(
            label("Edition progress: 0 of 6 handled").waitForExistence(timeout: 5),
            "Demo edition should freeze all six synthetic items"
        )
        snapshot("02-edition")

        // New chrome (#31): the edition strip's Continue opens the first unread entry (bottom accessory on iPhone,
        // sidebar on iPad). On iPhone, first open a row directly and come back, so both paths stay covered.
        let strip = app.buttons["edition-accessory"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            entries.firstMatch.tap()
            XCTAssertTrue(app.buttons["Mark read"].waitForExistence(timeout: 5), "Tapping a row did not open the reader")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(label("Edition progress: 0 of 6 handled").waitForExistence(timeout: 5))
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            toggleSidebar()
            XCTAssertTrue(label("Gwydion").waitForExistence(timeout: 5), "Sidebar header missing")
            XCTAssertTrue(strip.waitForExistence(timeout: 5), "Edition strip missing from the sidebar")
            snapshot("02a-sidebar")
            strip.tap()
            // Continue selects the first unread entry; in portrait the sidebar is an overlay, which it closes.
            let sidebarHeader = label("Gwydion")
            if sidebarHeader.exists, sidebarHeader.isHittable { toggleSidebar() }
        } else {
            XCTAssertTrue(strip.waitForExistence(timeout: 5), "Edition accessory missing above the tab bar")
            strip.tap()
        }
        // Continue opened the first entry in the reader.
        let markRead = app.buttons["Mark read"]
        XCTAssertTrue(markRead.waitForExistence(timeout: 5))
        snapshot("03-reader")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        markRead.tap()
        // The reader pages through the frozen edition: marking read moves on to the next unread entry.
        let next = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Freezing a chronological edition snapshot")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        // "Previous item" is only enabled once the reader has left the first page.
        let previous = app.buttons["Previous item"].firstMatch
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        XCTAssertTrue(previous.isEnabled, "The reader did not advance after Mark read")
        // Paging back shows the handled entry with its undo action.
        previous.tap()
        XCTAssertTrue(app.buttons["Read · Undo"].waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            snapshot("03b-reader-paged")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        } else {
            XCTAssertTrue(label("Edition progress: 1 of 6 handled").waitForExistence(timeout: 5))
            snapshot("03b-split-advanced")
        }

        // Skip every remaining entry (chronological demo order) with the trailing swipe action.
        let remaining = [
            "Why Finite Editions Restore Reading Closure",
            "Autonomous Drift Buoys Map Winter Sea-Ice Thickness Across Fram Strait",
            "Structured Concurrency Patterns for Feed Fetch Coordinators",
            "Auditing Editorial Color Palettes for WCAG AA Contrast",
            "Sponsored Announcement: Annual Hardware Showcase Passes",
        ]
        for (offset, title) in remaining.enumerated() {
            let row = entries.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            // Scroll until the whole row sits above the floating tab bar (iPhone) so the swipe
            // gesture lands on the row rather than on bar chrome.
            let barAllowance: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 160 : 24
            let safeBottom = app.windows.firstMatch.frame.maxY - barAllowance
            // Scroll in short drags, up or down, until the whole card sits between the navigation bar and the
            // bar allowance: edition cards are taller than one swipe's travel, so a plain swipe overshoots.
            let list = app.collectionViews.containing(.any, identifier: "edition-entry").firstMatch
            let surface = list.exists ? list : app.windows.firstMatch
            let safeTop = app.windows.firstMatch.frame.minY + 140
            var attempts = 0
            while attempts < 12 {
                // Cards with images (demo media, #44) are tall enough that a later row may not exist yet.
                let exists = row.exists
                let frame = exists ? row.frame : .zero
                if exists, row.isHittable, frame.maxY < safeBottom, frame.minY > safeTop { break }
                let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                let towardTop = !exists || frame.minY > safeTop
                let end = start.withOffset(CGVector(dx: 0, dy: towardTop ? -180 : 180))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
                attempts += 1
            }
            XCTAssertTrue(row.isHittable, "Row not reachable: \(title)")
            row.swipeLeft()
            let skip = app.buttons.matching(identifier: "row-skip").firstMatch
            XCTAssertTrue(skip.waitForExistence(timeout: 3), "Skip action did not appear for: \(title)")
            skip.tap()
            // Completing the edition re-lays out the list, so only intermediate rows are checked;
            // the completion card below proves the final skip landed.
            guard offset < remaining.count - 1 else { continue }
            let skipped = entries.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, "Skipped"))
            XCTAssertTrue(skipped.firstMatch.waitForExistence(timeout: 5), "Entry \(offset + 2) not marked skipped")
        }

        let complete = label("You're caught up with this edition.")
        // Back to the top of the edition list (on iPad the screen's centre is the reader column).
        let editionList = app.collectionViews.containing(.any, identifier: "edition-entry").firstMatch
        for _ in 0..<6 where !complete.exists { (editionList.exists ? editionList : app).swipeDown() }
        XCTAssertTrue(complete.waitForExistence(timeout: 10))
        snapshot("04-complete")
        // A finished edition offers nothing more in the chrome: no strip, no prompt to begin another.
        XCTAssertFalse(app.buttons["edition-accessory"].exists, "The edition strip must disappear once the edition is complete")

        // Saved: the item saved from the reader is listed and opens its notes (split on iPad).
        tab("Saved").tap()
        let savedRow = app.staticTexts["Designing Local-First Full-Text Search with SQLite FTS5"].firstMatch
        XCTAssertTrue(savedRow.waitForExistence(timeout: 5))
        savedRow.tap()
        XCTAssertTrue(app.buttons["Open original"].firstMatch.waitForExistence(timeout: 5))
        snapshot("05a-saved")

        tab("Sources").tap()
        XCTAssertTrue(app.staticTexts["Systems & Compilers Dispatch (Demo)"].waitForExistence(timeout: 5))
        snapshot("05-sources")

        tab("Search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("finite")
        let hit = app.staticTexts["Why Finite Editions Restore Reading Closure"]
        XCTAssertTrue(hit.waitForExistence(timeout: 5))
        snapshot("06-search")
        // Opening a result: pushed reader on iPhone, detail column on iPad.
        hit.tap()
        let body = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "When new articles arrive during a reading session")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        snapshot("06b-search-result")
    }

    /// The connect-account sheet opens, rejects a private-network server locally (no request is
    /// made), and cancels without storing anything. Real provider sign-in is a manual device check.
    @MainActor
    func testConnectMastodonRejectsPrivateServerLocally() throws {
        app = XCUIApplication()
        app.launchArguments = launchArguments
        app.launch()

        let demo = app.buttons["Explore with demo feeds"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        tab("Sources").tap()
        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let connect = app.buttons["Connect Mastodon account"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        connect.tap()

        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        snapshot("07-connect-mastodon")
        field.tap()
        field.typeText("localhost")
        app.buttons["Continue"].tap()
        let blocked = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "blocked")).firstMatch
        XCTAssertTrue(blocked.waitForExistence(timeout: 5))
        snapshot("08-connect-blocked")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Systems & Compilers Dispatch (Demo)"].waitForExistence(timeout: 5))
    }

    /// `--uitesting` plus an optional appearance override (UserDefaults argument domain).
    private var launchArguments: [String] {
        var arguments = ["--uitesting"]
        if let appearance = ProcessInfo.processInfo.environment["GWYDION_APPEARANCE"], !appearance.isEmpty {
            arguments += ["-app.appearance", appearance]
        }
        if let size = ProcessInfo.processInfo.environment["GWYDION_TEXT_SIZE"], !size.isEmpty {
            arguments += ["-UIPreferredContentSizeCategoryName", size]
        }
        return arguments
    }

    /// iPad: shows or hides the tab view's sidebar.
    @MainActor
    private func toggleSidebar() {
        // "ToggleSideBar" in the top tab bar when hidden; "ToggleSidebar" in the sidebar's own bar when shown.
        let toggle = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["ToggleSideBar", "ToggleSidebar"])).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "No sidebar toggle")
        toggle.tap()
    }

    /// The tab-bar button, not a same-named control elsewhere (the reader's "Saved" state, say).
    @MainActor
    private func tab(_ name: String) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[name]
        if !inTabBar.exists, UIDevice.current.userInterfaceIdiom == .phone {
            // The iPhone tab bar minimizes while scrolling down (iOS 26): tapping its collapsed tab expands it.
            let collapsed = app.tabBars.buttons.firstMatch
            if collapsed.exists {
                collapsed.tap()
                _ = inTabBar.waitForExistence(timeout: 3)
            }
        }
        return inTabBar.exists ? inTabBar : app.buttons[name].firstMatch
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
