import Foundation
import Testing
import GwydionCore
@testable import GwydionConnectors

/// Connector error details resolve from this package's catalog (issue #4) and keep their English text.
@Suite("ConnectorsLocalization")
struct ConnectorsLocalizationTests {
    private func resolve(_ value: String.LocalizationValue, _ language: String) -> String {
        String(localized: LocalizedStringResource(value, locale: Locale(identifier: language), bundle: .atURL(Bundle.module.bundleURL)))
    }

    @Test("Messages resolve in English and Danish with their values inserted")
    func resolvesInBothLanguages() {
        #expect(resolve("Invalid OPML document.", "en") == "Invalid OPML document.")
        #expect(resolve("Invalid OPML document.", "da") == "Ugyldigt OPML-dokument.")
        let handle = "alice.example"
        #expect(resolve("No Bluesky account was found for \(handle).", "da") == "Der blev ikke fundet nogen Bluesky-konto for alice.example.")
        let status = 400
        #expect(resolve("The sign-in server rejected the request (HTTP \(status)).", "da") == "Loginserveren afviste anmodningen (HTTP 400).")
    }

    @Test("Thrown details keep their English wording")
    func englishDetailIsUnchanged() {
        #expect(throws: GwydionError.malformed("Enter a Bluesky handle such as alice.bsky.social.")) {
            try AtprotoIdentityResolver.normalizeHandle("not a handle")
        }
        #expect(throws: GwydionError.malformed("XML entity declarations are rejected in OPML.")) {
            try OPMLCodec.parse(data: Data(#"<?xml version="1.0"?><!DOCTYPE x [<!ENTITY a "b">]><opml/>"#.utf8))
        }
    }
}
