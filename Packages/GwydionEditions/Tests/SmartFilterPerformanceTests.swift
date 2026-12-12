import Foundation
import Testing
import GwydionCore
@testable import GwydionEditions

// Opt-in smart filter benchmark (issue #17): 5,000 items × 50 rules must evaluate well under 100 ms
// on a Mac in a release build. Disabled unless GWYDION_PERF=1; `scripts/perf_baseline.sh` runs it
// (its `PerformanceBaselineTests` filter matches this suite's type name). Synthetic fixtures only.

private let perfEnabled = ProcessInfo.processInfo.environment["GWYDION_PERF"] == "1"

/// SplitMix64: deterministic across runs and machines.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Smart filter performance", .serialized, .enabled(if: perfEnabled))
struct SmartFilterPerformanceBaselineTests {
    private static let words = ["harbor", "lattice", "meridian", "quartz", "ember", "fjord", "cipher", "orbit", "tundra",
                                "blåbær", "øl", "æble", "café", "straße", "signal", "beacon", "canopy", "delta", "prism", "relay"]
        + (0..<400).map { "term\($0)" }

    private static func corpus(count: Int) -> [FeedItem] {
        var rng = SplitMix(state: 17)
        func sentence(_ n: Int) -> String {
            (0..<n).map { _ in words[Int(rng.next() % UInt64(words.count))] }.joined(separator: " ")
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return (0..<count).map { i in
            let social = i % 3 == 0
            let title = social ? "" : sentence(8)
            let body = i % 41 == 0 ? "https://example.com/\(i)" : sentence(social ? 40 : 120)
            return FeedItem(
                id: "item\(i)",
                sourceID: "src\(i % 50)",
                externalID: "e\(i)",
                canonicalURL: URL(string: "https://news\(i % 50).example.com/story/\(i % 4000)?utm_source=feed"),
                author: "Author \(i % 97) (@a\(i % 97)@example.social)",
                publishedAt: start.addingTimeInterval(-Double(i) * 60),
                ingestedAt: start,
                title: title,
                summary: String(body.prefix(220)),
                sanitizedBody: body,
                contentHash: "h\(i)",
                contentWarning: i % 29 == 0 ? "cw" : nil,
                language: ["en", "da", "de", nil][i % 4],
                isRepost: i % 7 == 0,
                isReply: i % 11 == 0
            )
        }
    }

    private static func rules() -> [SmartFilterRule] {
        let scopes: [KeywordScope] = [.any, .title, .text, .author, .sourceTitle]
        var rules: [SmartFilterRule] = (0..<38).map { i in
            SmartFilterRule(
                id: "kw\(i)",
                action: [.label, .collapse, .moveToFiltered][i % 3],
                condition: .keywords(KeywordCondition(
                    keywords: ["nomatch\(i)", words[(i * 7) % words.count] + (i % 2 == 0 ? "" : "x")],
                    scope: scopes[i % scopes.count],
                    match: i % 4 == 0 ? .substring : .wholeWord,
                    ignoresDiacritics: i % 5 != 0
                ))
            )
        }
        rules += [
            SmartFilterRule(id: "dup", condition: .duplicates(matchTitles: true)),
            SmartFilterRule(id: "repost", action: .collapse, condition: .reposts),
            SmartFilterRule(id: "reply", action: .label, condition: .replies),
            SmartFilterRule(id: "short", condition: .shortPosts(minimumCharacters: 50, exemptMedia: true)),
            SmartFilterRule(id: "link", action: .label, condition: .linkOnly),
            SmartFilterRule(id: "cw", action: .collapse, condition: .contentWarning),
            SmartFilterRule(id: "lang", condition: .languages(allowed: ["en", "da"], filterUnknown: false)),
            SmartFilterRule(id: "src1", condition: .mutedSource(sourceID: "src3")),
            SmartFilterRule(id: "src2", condition: .mutedSource(sourceID: "src9")),
            SmartFilterRule(id: "src3", condition: .mutedSource(sourceID: "src27")),
            SmartFilterRule(id: "au1", condition: .mutedAuthor(name: "a5@example.social", sourceID: nil)),
            SmartFilterRule(id: "au2", condition: .mutedAuthor(name: "Author 6 (@a6@example.social)", sourceID: nil)),
        ]
        return rules
    }

    @Test func fiveThousandItemsFiftyRules() {
        let items = Self.corpus(count: 5_000)
        let rules = Self.rules()
        #expect(rules.count == 50)
        let titles = Dictionary(uniqueKeysWithValues: (0..<50).map { ("src\($0)", "Source \(Self.words[$0 % Self.words.count])") })
        let clock = ContinuousClock()
        var samples: [Double] = []
        var decisions: [String: FilterDecision] = [:]
        for _ in 0..<7 {
            let start = clock.now
            decisions = SmartFilter.evaluate(items, rules: rules, sourceTitles: titles)
            let elapsed = clock.now - start
            samples.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        }
        samples.sort()
        let median = samples[samples.count / 2]
        print("PERF smart-filter 5000 items x 50 rules: median \(String(format: "%.1f", median)) ms, max \(String(format: "%.1f", samples.last ?? 0)) ms, decisions \(decisions.count)")
        #expect(!decisions.isEmpty)
        #expect(median < 100, "budget: well under 100 ms on a Mac (release build)")
    }
}
