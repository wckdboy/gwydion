import Foundation
import Testing
import GwydionCore
@testable import GwydionNetworking

/// Networking error details resolve from this package's catalog (issue #4) and keep their English text.
@Suite("NetworkingLocalization")
struct NetworkingLocalizationTests {
    private func resolve(_ value: String.LocalizationValue, _ language: String) -> String {
        String(localized: LocalizedStringResource(value, locale: Locale(identifier: language), bundle: .atURL(Bundle.module.bundleURL)))
    }

    @Test("Messages resolve in English and Danish with their values inserted")
    func resolvesInBothLanguages() {
        #expect(resolve("Request timed out.", "en") == "Request timed out.")
        #expect(resolve("Request timed out.", "da") == "Anmodningen fik timeout.")
        let status = 503
        #expect(resolve("Server error HTTP \(status)", "da") == "Serverfejl HTTP 503")
        let url = "https://example.com/feed"
        #expect(resolve("HTTP \(status) for \(url)", "en") == "HTTP 503 for https://example.com/feed")
    }

    @Test("Status mapping keeps its English detail text")
    func englishDetailIsUnchanged() {
        let response = HTTPResponse(
            statusCode: 503,
            headers: [:],
            body: Data(),
            finalURL: URL(string: "https://example.com/feed")!
        )
        #expect(throws: GwydionError.transient("Server error HTTP 503")) { try HTTPStatusMapper.validate(response) }
    }
}
