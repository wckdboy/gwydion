import os

/// Signpost intervals for Instruments (issue #51): launch to first content, starting an edition, and opening the
/// reader. They appear under the "Points of Interest" instrument, subsystem `app.gwydion.Gwydion`. Signposts cost
/// next to nothing when no tool is recording and carry no user data (names only, never item text or URLs).
@MainActor
enum PerformanceSignposts {
    static let signposter = OSSignposter(subsystem: "app.gwydion.Gwydion", category: .pointsOfInterest)

    private static var launch: OSSignpostIntervalState?
    private static var reader: OSSignpostIntervalState?

    /// From the composition root starting to open the library until the first reload has filled the UI state.
    static func beginLaunch() {
        guard launch == nil else { return }
        launch = signposter.beginInterval("Launch to first content")
    }

    static func endLaunch() {
        guard let state = launch else { return }
        signposter.endInterval("Launch to first content", state)
        launch = nil
    }

    /// From the reader being built for a selection until it is on screen. Repeated calls while one is pending are
    /// ignored (SwiftUI may build the destination more than once).
    static func beginReaderOpen() {
        guard reader == nil else { return }
        reader = signposter.beginInterval("Open reader")
    }

    static func endReaderOpen() {
        guard let state = reader else { return }
        signposter.endInterval("Open reader", state)
        reader = nil
    }
}
