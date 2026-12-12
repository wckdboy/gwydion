import XCTest

/// Web spaces (issue #43, ADR-0006): the experimental gate, adding spaces and the Spaces list. No space is opened,
/// so no website is loaded and the test makes no network requests.
/// Uses the same `GWYDION_SCREENSHOT_DIR` / `GWYDION_APPEARANCE` switches as the smoke test.
final class GwydionWebSpacesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testWebSpacesGateAddAndList() throws {
        launchWithDemo()
        XCTAssertFalse(tab("Spaces").exists, "Spaces must be hidden until the experimental switch is on")

        // Settings → Experimental → Web spaces: off by default; turning it on explains first.
        openSettings()
        let toggle = app.switches["settings-web-spaces"]
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0", "Web spaces must be off by default")
        flip(toggle)
        XCTAssertTrue(app.staticTexts["Turn on web spaces?"].waitForExistence(timeout: 5), "Turning web spaces on must explain first")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "experimental")).firstMatch.exists)
        snapshot("40-web-spaces-alert")
        app.buttons["Turn On"].tap()
        XCTAssertTrue(waitForValue(toggle, "1"), "Web spaces did not switch on")
        snapshot("41-settings-experimental")
        app.buttons["Done"].firstMatch.tap()

        // The Spaces tab appears, empty.
        let spaces = tab("Spaces")
        XCTAssertTrue(spaces.waitForExistence(timeout: 5), "Spaces tab missing after turning web spaces on")
        spaces.tap()
        XCTAssertTrue(app.staticTexts["No spaces yet"].waitForExistence(timeout: 5))
        snapshot("42-spaces-empty")

        // Add: the catalog is offered, a plain-http address is refused, an HTTPS site is added.
        app.buttons["add-space"].firstMatch.tap()
        XCTAssertTrue(app.buttons["suggested-space-x"].waitForExistence(timeout: 5), "Catalog missing")
        XCTAssertTrue(app.buttons["suggested-space-instagram"].exists)
        snapshot("43-add-space")
        let address = app.textFields["space-address"]
        scrollTo(address)
        address.tap()
        dismissKeyboardTip()
        address.typeText("http://social.example")
        app.buttons["add-custom-space"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "secure websites")).firstMatch
                .waitForExistence(timeout: 5),
            "A plain-http address must be refused"
        )
        replace(address, with: "social.example")
        let name = app.textFields["space-name"]
        name.tap()
        name.typeText("Example Social")
        app.buttons["add-custom-space"].tap()

        let rows = app.descendants(matching: .any).matching(identifier: "space-row")
        let row = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Example Social, website social.example")).firstMatch
        if !row.waitForExistence(timeout: 5) { snapshot("43b-after-add-custom") }
        XCTAssertTrue(row.exists, "The custom space is not in the list")

        // A suggested platform, added without opening it.
        app.buttons["add-space"].firstMatch.tap()
        let x = app.buttons["suggested-space-x"]
        XCTAssertTrue(x.waitForExistence(timeout: 5))
        x.tap()
        XCTAssertTrue(rows.matching(NSPredicate(format: "label BEGINSWITH %@", "X, website x.com")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
        snapshot("44-spaces-list")

        // Turning the switch off hides the tab but keeps the spaces.
        openSettings()
        scrollTo(toggle)
        flip(toggle)
        XCTAssertTrue(waitForValue(toggle, "0"))
        XCTAssertTrue(app.buttons["settings-remove-all-spaces"].exists, "Spaces must be kept when the switch is off")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertFalse(tab("Spaces").waitForExistence(timeout: 2), "Spaces tab still shown after turning web spaces off")

        openSettings()
        scrollTo(toggle)
        flip(toggle)
        app.buttons["Turn On"].firstMatch.tap()
        XCTAssertTrue(waitForValue(toggle, "1"))
        app.buttons["Done"].firstMatch.tap()
        tab("Spaces").tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Spaces were not kept while the switch was off")

        // Remove all spaces, from Settings.
        openSettings()
        let removeAll = app.buttons["settings-remove-all-spaces"]
        scrollTo(removeAll)
        removeAll.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Remove All Spaces")).element(boundBy: 1)
        if confirm.waitForExistence(timeout: 3) {
            confirm.tap()
        } else {
            app.sheets.buttons["Remove All Spaces"].firstMatch.tap()
        }
        app.buttons["Done"].firstMatch.tap()
        tab("Spaces").tap()
        XCTAssertTrue(app.staticTexts["No spaces yet"].waitForExistence(timeout: 5), "Remove All Spaces left spaces behind")
    }

    // MARK: Helpers (same as GwydionFiltersProvidersUITests)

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
        app.launchArguments = arguments
        app.launch()
        let demo = app.buttons["Explore with demo feeds"]
        XCTAssertTrue(demo.waitForExistence(timeout: 15))
        demo.tap()
        XCTAssertTrue(app.buttons["Begin edition"].waitForExistence(timeout: 10))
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
