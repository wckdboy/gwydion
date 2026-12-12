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
        "Packages/GwydionNetworking/Sources/Localizable.xcstrings",
        "Packages/GwydionConnectors/Sources/Localizable.xcstrings",
        "Packages/GwydionEditions/Sources/Localizable.xcstrings",
        "Packages/GwydionDesignSystem/Sources/Localizable.xcstrings",
        "Packages/GwydionFeatures/Sources/Localizable.xcstrings",
        "Packages/GwydionWebSpaces/Sources/Localizable.xcstrings",
        "Apps/Gwydion/Resources/InfoPlist.xcstrings",
        // App Intents titles and App Shortcut phrases (issue #54).
        "Apps/Gwydion/Resources/Localizable.xcstrings",
        "Apps/Gwydion/Resources/AppShortcuts.xcstrings",
    ]

    /// Foundation-only packages localize with `String(localized: "…", bundle: .module)`; each literal
    /// must have a key in the package's own catalog or it silently stays English.
    private static let foundationPackages = [
        "Packages/GwydionCore",
        "Packages/GwydionNetworking",
        "Packages/GwydionConnectors",
        "Packages/GwydionEditions",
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

    /// The literals passed to `String(localized: "…"`, as regular expressions that match the catalog
    /// key: literal text is escaped and each `\(…)` interpolation becomes a `%@`/`%lld` placeholder.
    private static func localizedLiteralPatterns(in source: String) throws -> [(literal: String, pattern: Regex<AnyRegexOutput>)] {
        let marker = "String(localized: \""
        var results: [(String, Regex<AnyRegexOutput>)] = []
        var rest = source[...]
        while let start = rest.range(of: marker) {
            var index = start.upperBound
            var literal = "", pattern = "", text = ""
            func flushText() {
                pattern += NSRegularExpression.escapedPattern(for: text)
                text = ""
            }
            while index < rest.endIndex, rest[index] != "\"" {
                let character = rest[index]
                index = rest.index(after: index)
                guard character == "\\", index < rest.endIndex else {
                    text.append(character)
                    literal.append(character)
                    continue
                }
                let escaped = rest[index]
                index = rest.index(after: index)
                guard escaped == "(" else {
                    text.append(escaped)
                    literal.append(escaped)
                    continue
                }
                var depth = 1
                while index < rest.endIndex, depth > 0 {
                    if rest[index] == "(" { depth += 1 }
                    if rest[index] == ")" { depth -= 1 }
                    index = rest.index(after: index)
                }
                flushText()
                pattern += "%(?:lld|@)"
                literal += "%…"
            }
            flushText()
            results.append((literal, try Regex(pattern)))
            rest = rest[index...]
        }
        return results
    }

    @Test("Every String(localized:) literal in a Foundation-only package has a key in its catalog",
          arguments: foundationPackages)
    func foundationLiteralsHaveCatalogKeys(package: String) throws {
        let keys = Array(try Self.catalog("\(package)/Sources/Localizable.xcstrings").keys)
        let sources = Self.repositoryRoot.appendingPathComponent("\(package)/Sources")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var count = 0
        for file in files {
            for (literal, pattern) in try Self.localizedLiteralPatterns(in: String(contentsOf: file, encoding: .utf8)) {
                count += 1
                #expect(keys.contains { $0.wholeMatch(of: pattern) != nil }, "No catalog key for “\(literal)” (\(file.lastPathComponent))")
            }
        }
        #expect(count > 0, "No localized literals found in \(package)")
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
        let host = "10.0.0.1"
        #expect(resolve("Private or local network host '\(host)' is blocked by default.", "en")
            == "Private or local network host '10.0.0.1' is blocked by default.")
        #expect(resolve("Private or local network host '\(host)' is blocked by default.", "da")
            == "Værten '10.0.0.1' på et privat eller lokalt netværk er blokeret som standard.")
    }

    @Test("URL validation messages keep their English wording (UI tests match it)")
    func urlValidationEnglishIsUnchanged() {
        #expect(throws: GwydionError.unsafeURL("Private or local network host 'localhost' is blocked by default.")) {
            try URLValidator.validateFetchURL(URL(string: "https://localhost/feed")!)
        }
        #expect(throws: GwydionError.unsafeURL("Scheme 'ftp' is not permitted for feed fetching.")) {
            try URLValidator.validateFetchURL(URL(string: "ftp://example.com/feed")!)
        }
    }
}
