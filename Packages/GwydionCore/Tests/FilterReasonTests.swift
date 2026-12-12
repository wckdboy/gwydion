import Foundation
import Testing
@testable import GwydionCore

@Suite("FilterReason")
struct FilterReasonTests {
    @Test("A muted keyword encodes to the stable reason code and decodes back")
    func mutedKeywordRoundTrip() {
        let reason = FilterReason.mutedKeyword("sports")
        #expect(reason.storedValue == "muted-keyword:sports")
        #expect(FilterReason(storedValue: reason.storedValue) == reason)
    }

    @Test("Keywords are kept verbatim, including colons, spaces and non-Latin text",
          arguments: ["a:b:c", " two words ", "fodbold-VM", "كرة القدم", "“quoted”"])
    func keywordIsVerbatim(keyword: String) {
        let stored = FilterReason.mutedKeyword(keyword).storedValue
        #expect(FilterReason(storedValue: stored) == .mutedKeyword(keyword))
    }

    @Test("Legacy and unknown stored text decodes as unrecognized and is preserved verbatim",
          arguments: ["Matches muted keyword “sports”", "muted", "", "muted-keyword:", "Muted-Keyword:sports", "other-code:x"])
    func legacyFallback(stored: String) {
        let reason = FilterReason(storedValue: stored)
        #expect(reason == .unrecognized(stored))
        #expect(reason.storedValue == stored)
    }
}

@Suite("SmartFilterReason")
struct SmartFilterReasonTests {
    static let all: [SmartFilterReason] = [
        .mutedKeyword("a:b"), .duplicate(originalSource: "The Daily: Morning"), .repost, .reply,
        .shortPost(minimumCharacters: 40), .linkOnly, .contentWarning, .language("de"),
        .mutedSource("Blåbær Blog"), .mutedAuthor("Alice (@alice@example.social)"),
    ]

    @Test("Every reason encodes to a stable code and decodes back", arguments: all)
    func roundTrip(reason: SmartFilterReason) {
        #expect(SmartFilterReason(storedValue: reason.storedValue) == reason)
    }

    @Test("Stored codes are a persisted contract")
    func storedCodes() {
        #expect(Self.all.map(\.storedValue) == [
            "muted-keyword:a:b", "duplicate:The Daily: Morning", "repost", "reply", "short-post:40", "link-only",
            "content-warning", "language:de", "muted-source:Blåbær Blog", "muted-author:Alice (@alice@example.social)",
        ])
    }

    @Test("Malformed or unknown codes stay verbatim",
          arguments: ["", "duplicate:", "short-post:abc", "short-post:0", "short-post:007", "repost:x", "Reply", "language:", "x:y"])
    func unrecognized(stored: String) {
        #expect(SmartFilterReason(storedValue: stored) == .unrecognized(stored))
        #expect(SmartFilterReason(storedValue: stored).localizedExplanation == stored)
    }

    @Test("The legacy two-case FilterReason keeps decoding, and explains every code")
    func legacyBridge() {
        #expect(FilterReason(storedValue: "repost") == .unrecognized("repost"))
        #expect(FilterReason(storedValue: "repost").smartReason == .repost)
        #expect(FilterReason(storedValue: "muted-keyword:x").smartReason == .mutedKeyword("x"))
        #expect(FilterReason(storedValue: "repost").localizedExplanation == SmartFilterReason.repost.localizedExplanation)
        #expect(FilterReason(storedValue: "repost").localizedExplanation != "repost")
    }

    @Test("Explanations are sentences that carry their argument as data", arguments: all)
    func explanationsCarryArguments(reason: SmartFilterReason) {
        let text = reason.localizedExplanation
        #expect(!text.isEmpty)
        #expect(text != reason.storedValue)
        switch reason {
        case let .mutedKeyword(value), let .duplicate(value), let .mutedSource(value), let .mutedAuthor(value):
            #expect(text.contains(value))
        case let .shortPost(minimum):
            #expect(text.contains("\(minimum)"))
        default:
            break
        }
    }

    @Test("Explanations resolve from the Core catalog in English and Danish")
    func englishAndDanish() {
        func resolve(_ value: String.LocalizationValue, _ language: String) -> String {
            String(localized: LocalizedStringResource(value, locale: Locale(identifier: language), bundle: .atURL(Bundle.module.bundleURL)))
        }
        let source = "Blåbær Blog", one = 1, forty = 40
        #expect(resolve("Duplicate of an earlier post from “\(source)”", "en") == "Duplicate of an earlier post from “Blåbær Blog”")
        #expect(resolve("Duplicate of an earlier post from “\(source)”", "da") == "Dublet af et tidligere indlæg fra »Blåbær Blog«")
        #expect(resolve("Repost or boost", "da") == "Genopslag eller boost")
        #expect(resolve("Reply to another post", "da") == "Svar på et andet indlæg")
        #expect(resolve("Shorter than \(one) characters", "en") == "Shorter than 1 character")
        #expect(resolve("Shorter than \(forty) characters", "en") == "Shorter than 40 characters")
        #expect(resolve("Shorter than \(forty) characters", "da") == "Kortere end 40 tegn")
        #expect(resolve("Only a link", "da") == "Kun et link")
        #expect(resolve("Has a content warning", "da") == "Har en indholdsadvarsel")
        #expect(resolve("Language not on your list: \(source)", "da") == "Sproget er ikke på din liste: Blåbær Blog")
        #expect(resolve("From muted source “\(source)”", "da") == "Fra den skjulte kilde »Blåbær Blog«")
        #expect(resolve("By muted author “\(source)”", "da") == "Af den skjulte forfatter »Blåbær Blog«")
        #expect(resolve("Matches muted keyword “\(source)”", "da") == "Matcher filterordet »Blåbær Blog«")
    }
}
