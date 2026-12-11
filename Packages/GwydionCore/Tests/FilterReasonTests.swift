import Foundation
import Testing
import GwydionCore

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
