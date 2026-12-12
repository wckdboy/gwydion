import XCTest

/// Filters (issue #17) and the provider picker (issue #18) on synthetic demo data: no network requests.
/// Uses the same `GWYDION_SCREENSHOT_DIR` / `GWYDION_APPEARANCE` switches as the smoke test.
final class GwydionFiltersProvidersUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Settings → Filters: a smart rule switches on; a keyword rule set to Collapse shows a collapsed entry in
    /// the next edition, which expands in place; Mute source confirms and leaves the active edition as it is.
    @MainActor
    func testFiltersSmartRuleCollapseAndMute() throws {
        launchWithDemo()

        openFilters()
        let reposts = app.switches["smart-rule-reposts"]
        XCTAssertTrue(reposts.waitForExistence(timeout: 5))
        XCTAssertEqual(reposts.value as? String, "0")
        flip(reposts)
        XCTAssertTrue(waitForValue(reposts, "1"), "Reposts rule did not switch on")
        // Switched on, the rule offers its action.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Action")).firstMatch.waitForExistence(timeout: 5))
        snapshot("10-filters")

        // A keyword rule that collapses the sponsored demo item.
        let addRule = app.buttons["add-keyword-rule"]
        scrollTo(addRule)
        addRule.tap()
        let field = app.textFields["keyword-field"].exists ? app.textFields["keyword-field"] : app.textViews["keyword-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        dismissKeyboardTip()
        field.typeText("Sponsored")
        let action = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Action")).firstMatch
        scrollTo(action)
        action.tap()
        let collapse = app.buttons["Collapse"].firstMatch
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        collapse.tap()
        snapshot("11-keyword-rule")
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Sponsored")).firstMatch.waitForExistence(timeout: 5))
        snapshot("12-filters-keyword")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()

        tab("Today").tap()
        let begin = app.buttons["Begin edition"]
        XCTAssertTrue(begin.waitForExistence(timeout: 10))
        begin.tap()
        let show = app.buttons["collapsed-show"].firstMatch
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(label("Edition progress: 0 of 6 handled").waitForExistence(timeout: 10))
        for _ in 0..<8 where !(show.exists && show.isHittable) { list.swipeUp() }
        snapshot("13-collapsed-entry")
        XCTAssertTrue(show.waitForExistence(timeout: 5), "The sponsored item should be collapsed")
        show.tap()
        XCTAssertFalse(app.buttons["collapsed-show"].exists, "Show should expand the entry in place")
        snapshot("14-expanded-entry")

        // Mute a source from an entry's menu: confirmed, applies to the next edition only.
        for _ in 0..<8 where !label("Edition progress: 0 of 6 handled").exists { list.swipeDown() }
        let entry = app.descendants(matching: .any).matching(identifier: "edition-entry").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.press(forDuration: 1.2)
        let mute = app.buttons["Mute source"]
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        mute.tap()
        let notice = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "next edition")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        snapshot("15-muted-notice")
        XCTAssertTrue(label("Edition progress: 0 of 6 handled").exists, "Muting must not change the active edition")
    }

    /// Add source: picking a provider shows its hint; typing recognises the platform live; YouTube and Reddit
    /// explain why they cannot be added, and Find stays disabled for them.
    @MainActor
    func testAddSourceProviderPickerAndRecognition() throws {
        launchWithDemo()
        tab("Sources").tap()
        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let addSource = app.buttons["add-source"].firstMatch
        XCTAssertTrue(addSource.waitForExistence(timeout: 5))
        addSource.tap()

        let mastodon = app.buttons["provider-mastodon"]
        XCTAssertTrue(mastodon.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["provider-youtube"].exists, "YouTube needs owner sign-off (ADR-0004)")
        snapshot("20-add-source")
        mastodon.tap()
        let hint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "@name@mastodon.social")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        snapshot("21-add-source-mastodon")

        let field = app.textFields["source-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        dismissKeyboardTip()
        field.typeText("!example@lemmy.world")
        let detected = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Recognised: Lemmy")).firstMatch
        XCTAssertTrue(detected.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Find"].isEnabled)
        snapshot("22-recognised-lemmy")

        replace(field, with: "youtube.com/@example")
        let youtube = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "YouTube is turned off")).firstMatch
        XCTAssertTrue(youtube.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Find"].isEnabled)
        snapshot("23-youtube-unavailable")

        replace(field, with: "reddit.com/r/swift")
        let reddit = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Reddit")).firstMatch
        XCTAssertTrue(reddit.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Find"].isEnabled)

        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Systems & Compilers Dispatch (Demo)"].waitForExistence(timeout: 5))
        snapshot("24-sources-badges")
    }

    /// YouTube is the user's decision (issue #29): off by default; turning it on asks first, then the picker offers
    /// YouTube and a channel link is recognised and can be looked up.
    @MainActor
    func testYouTubeOptIn() throws {
        launchWithDemo()
        openSettings()
        let youtube = app.switches["settings-youtube"]
        scrollTo(youtube)
        XCTAssertEqual(youtube.value as? String, "0", "YouTube must be off by default")
        flip(youtube)
        let turnOn = app.buttons["Turn On"]
        XCTAssertTrue(turnOn.waitForExistence(timeout: 5), "Turning YouTube on must ask first")
        snapshot("25-youtube-confirm")
        turnOn.tap()
        XCTAssertTrue(waitForValue(youtube, "1"), "YouTube did not switch on")
        app.buttons["Done"].firstMatch.tap()

        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let addSource = app.buttons["add-source"].firstMatch
        XCTAssertTrue(addSource.waitForExistence(timeout: 5))
        addSource.tap()
        XCTAssertTrue(app.buttons["provider-youtube"].waitForExistence(timeout: 5), "YouTube should be offered once on")
        let field = app.textFields["source-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        dismissKeyboardTip()
        field.typeText("youtube.com/@example")
        let detected = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Recognised: YouTube")).firstMatch
        XCTAssertTrue(detected.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Find"].isEnabled)
        snapshot("26-youtube-recognised")
        app.buttons["Cancel"].tap()
    }

    /// Services whose robots.txt disallows feeds are the user's decision too (issue #36): each is off by default;
    /// turning one on asks first, then its links are recognised and can be looked up, while the others stay refused.
    @MainActor
    func testRobotsServicesOptIn() throws {
        launchWithDemo()
        openSettings()
        let lobsters = app.switches["settings-robots-lobsters"]
        scrollTo(lobsters)
        XCTAssertEqual(lobsters.value as? String, "0", "Lobsters must be off by default")
        XCTAssertEqual(app.switches["settings-robots-stackExchange"].value as? String, "0", "Stack Exchange must be off by default")
        flip(lobsters)
        let turnOn = app.buttons["Turn On"]
        XCTAssertTrue(turnOn.waitForExistence(timeout: 5), "Turning a robots.txt service on must ask first")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "robots.txt")).firstMatch.exists)
        snapshot("27-robots-confirm")
        turnOn.tap()
        XCTAssertTrue(waitForValue(lobsters, "1"), "Lobsters did not switch on")
        app.buttons["Done"].firstMatch.tap()

        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let addSource = app.buttons["add-source"].firstMatch
        XCTAssertTrue(addSource.waitForExistence(timeout: 5))
        addSource.tap()
        let field = app.textFields["source-address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        dismissKeyboardTip()
        field.typeText("lobste.rs/t/swift")
        let detected = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Recognised: Lobsters")).firstMatch
        XCTAssertTrue(detected.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Find"].isEnabled)
        snapshot("28-lobsters-recognised")

        // Stack Exchange is still off: refused with a pointer to Settings, and Find stays disabled.
        replace(field, with: "stackoverflow.com/questions/tagged/swift")
        let refused = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Stack Exchange is turned off")).firstMatch
        XCTAssertTrue(refused.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Find"].isEnabled)
        app.buttons["Cancel"].tap()
    }

    // MARK: Helpers

    /// A fresh simulator shows a one-time keyboard tip ("slide to type") that swallows typing.
    @MainActor
    private func dismissKeyboardTip() {
        let tip = app.buttons["Continue"]
        if tip.waitForExistence(timeout: 2) { tip.tap() }
    }

    @MainActor
    private func launchWithDemo() {
        app = XCUIApplication()
        var arguments = ["--uitesting"]
        if let appearance = ProcessInfo.processInfo.environment["GWYDION_APPEARANCE"], !appearance.isEmpty {
            arguments += ["-app.appearance", appearance]
        }
        if let size = ProcessInfo.processInfo.environment["GWYDION_TEXT_SIZE"], !size.isEmpty {
            arguments += ["-UIPreferredContentSizeCategoryName", size]
        }
        app.launchArguments = arguments
        app.launch()
        let demo = app.buttons["Explore with demo feeds"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        XCTAssertTrue(app.buttons["Begin edition"].waitForExistence(timeout: 10))
    }

    /// Sources → Settings (a toolbar button, or inside the overflow menu).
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

    /// Sources → Settings → Filters.
    @MainActor
    private func openFilters() {
        openSettings()
        let filters = app.buttons["settings-filters"].firstMatch
        scrollTo(filters)
        filters.tap()
    }

    /// Taps a SwiftUI toggle's switch (the row's centre is its label).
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
    private func scrollTo(_ element: XCUIElement) {
        var attempts = 0
        while !(element.exists && element.isHittable), attempts < 10 {
            app.swipeUp()
            attempts += 1
        }
        XCTAssertTrue(element.isHittable, "Not reachable: \(element)")
    }

    @MainActor
    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        if let current = field.value as? String, !current.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }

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
