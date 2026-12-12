import XCTest

/// Opt-in UI performance measurements (issue #51): scrolling Today's edition cards and paging immersive mode on a
/// synthetic 2,000-item library with images (`--uitesting-large-library`, in-memory, drawn on the device; no
/// network). Skipped unless the runner's environment has `GWYDION_PERF_UI=1` (pass
/// `TEST_RUNNER_GWYDION_PERF_UI=1` to `xcodebuild test`). Simulator numbers are relative only: compare runs on
/// the same machine and simulator, never against device budgets.
final class GwydionPerformanceUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GWYDION_PERF_UI"] == "1", "Set GWYDION_PERF_UI=1 to run")
    }

    @MainActor
    func testScrollEditionCards() throws {
        launchLargeEdition()
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStop]
        options.iterationCount = 5
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            list.swipeUp(velocity: .fast)
            stopMeasuring()
            list.swipeDown(velocity: .fast)
        }
    }

    @MainActor
    func testPageImmersive() throws {
        launchLargeEdition()
        let button = app.buttons["today-immersive"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        XCTAssertTrue(label("1 of 50").waitForExistence(timeout: 10))
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTClockMetric(), XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            for _ in 0..<4 { app.swipeUp() }
        }
    }

    @MainActor
    private func launchLargeEdition() {
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-large-library"]
        app.launch()
        let begin = app.buttons["Begin edition"]
        XCTAssertTrue(begin.waitForExistence(timeout: 30))
        begin.tap()
        XCTAssertTrue(label("Edition progress: 0 of 50 handled").waitForExistence(timeout: 15))
    }

    @MainActor
    private func label(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
    }
}
