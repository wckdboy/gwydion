import Foundation
import Testing
@testable import GwydionCore

/// Guards the English/Danish string catalogs of every package (AGENTS.md: externalize all strings).
/// The catalog files are read as JSON so this suite covers the UI packages too, which have no test
/// target, without importing SwiftUI here.
@Suite("Localization")
struct LocalizationTests {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // GwydionCore
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent()

    private static let catalogPaths = [
        "Packages/GwydionCore/Sources/Localizable.xcstrings",
        "Packages/GwydionEditions/Sources/Localizable.xcstrings",
        "Packages/GwydionDesignSystem/Sources/Localizable.xcstrings",
        "Packages/GwydionFeatures/Sources/Localizable.xcstrings",
        "Apps/Gwydion/Resources/InfoPlist.xcstrings",
    ]

    private static func catalog(_ path: String) throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(path))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["sourceLanguage"] as? String == "en")
        return try #require(json["strings"] as? [String: [String: Any]])
    }

    /// Format specifier types in order of appearance, ignoring positional prefixes (`%1$lld` → `lld`).
    private static func specifiers(_ text: String) -> [String] {
        let regex = #/%(?:\d+\$)?(lld|ld|d|@|#@\w+@)/#
        return text.matches(of: regex).map { String($0.output.1) }
    }

    /// Every rendered form of a localization: a plain value, or each plural variant.
    private static func forms(_ localization: [String: Any]) -> [String] {
        if let unit = localization["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
            return [value]
        }
        let variations = localization["variations"] as? [String: Any]
        let plural = variations?["plural"] as? [String: [String: Any]] ?? [:]
        return plural.values.compactMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
    }

    @Test("Every key has a translated Danish value with the same placeholders", arguments: catalogPaths)
    func danishIsCompleteAndPlaceholderSafe(path: String) throws {
        let strings = try Self.catalog(path)
        #expect(!strings.isEmpty)
        for (key, entry) in strings {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            let danish = try #require(localizations["da"], "Missing Danish for “\(key)” in \(path)")
            let forms = Self.forms(danish)
            #expect(!forms.isEmpty, "No Danish value for “\(key)” in \(path)")
            let expected = Self.specifiers(key).sorted()
            for form in forms where !form.contains("%#@") {
                #expect(Self.specifiers(form).sorted() == expected, "Placeholder mismatch for “\(key)”: “\(form)”")
            }
            for form in forms where form.contains("%#@") {
                #expect(Self.specifiers(form).count == expected.count, "Substitution count mismatch for “\(key)”")
            }
        }
    }

    @Test("English plural variants keep today's wording for counts other than one", arguments: catalogPaths)
    func englishPluralOtherMatchesSourceKey(path: String) throws {
        for (key, entry) in try Self.catalog(path) {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            guard let english = localizations["en"],
                  let plural = (english["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]]
            else { continue }
            let other = (plural["other"]?["stringUnit"] as? [String: Any])?["value"] as? String
            #expect(other == key, "English “other” form must equal the source key “\(key)”")
        }
    }

    @Test("GwydionCore errors resolve from the package catalog in English and Danish, with plurals")
    func coreErrorsResolveInBothLanguages() {
        func resolve(_ value: String.LocalizationValue, _ language: String) -> String {
            String(localized: LocalizedStringResource(value, locale: Locale(identifier: language), bundle: .atURL(Bundle.module.bundleURL)))
        }
        #expect(resolve("Source rate limited.", "en") == "Source rate limited.")
        #expect(resolve("Source rate limited.", "da") == "Kilden begrænser antallet af forespørgsler.")
        let one = 1, many = 2048
        #expect(resolve("Response exceeded maximum allowed size (\(one) bytes).", "en") == "Response exceeded maximum allowed size (1 byte).")
        #expect(resolve("Response exceeded maximum allowed size (\(many) bytes).", "da").hasSuffix("bytes)."))
        #expect(resolve("Response exceeded maximum allowed size (\(one) bytes).", "da").hasSuffix("(1 byte)."))
        #expect(resolve("Blocked unsafe URL: \("x")", "da") == "Usikker URL blokeret: x")
    }
}
