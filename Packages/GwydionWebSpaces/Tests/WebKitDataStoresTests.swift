import Foundation
import Testing
@testable import GwydionWebSpaces

/// Regression (issue #43): WebKit's class-level store functions crashed with SIGSEGV when called before any WebKit
/// object existed in the process ("Remove All Spaces" with no space opened yet). The live implementation must
/// initialize WebKit first. Uses a random identifier, so no real store is touched.
@MainActor
@Suite("Live WebKit data stores")
struct WebKitDataStoresTests {
    @Test("Listing and deleting stores works before any web view exists")
    func worksBeforeAnyWebView() async throws {
        let stores = WebKitDataStores()
        let unknown = UUID()
        #expect(!(await stores.allStoreIDs()).contains(unknown))
        try await stores.removeStore(unknown)
    }
}
