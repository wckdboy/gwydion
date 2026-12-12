import Foundation
import Testing
import GwydionCore
import GwydionStorage
@testable import GwydionEditions

// Smart filter rules (issue #17). Synthetic fixtures only.

private func post(
    _ id: String,
    source: String = "a",
    title: String = "",
    body: String = "",
    summary: String? = nil,
    author: String? = nil,
    url: String? = nil,
    publishedAt: Date = t0,
    ingestedAt: Date = t0,
    contentWarning: String? = nil,
    language: String? = nil,
    isRepost: Bool = false,
    isReply: Bool = false,
    attachments: Int = 0
) -> FeedItem {
    FeedItem(
        id: id,
        sourceID: source,
        externalID: id,
        canonicalURL: url.flatMap(URL.init(string:)),
        author: author,
        publishedAt: publishedAt,
        ingestedAt: ingestedAt,
        title: title,
        summary: summary ?? String(body.prefix(220)),
        sanitizedBody: body,
        contentHash: ContentHasher.sha256Hex(id + title + body),
        contentWarning: contentWarning,
        language: language,
        isRepost: isRepost,
        isReply: isReply,
        attachments: (0..<attachments).map {
            Attachment(id: "\(id)-m\($0)", itemID: id, mediaURL: URL(string: "https://media.example.com/\(id)/\($0).png")!, kind: .image)
        }
    )
}

private func rule(_ id: String, _ condition: FilterCondition, action: FilterAction = .moveToFiltered, enabled: Bool = true) -> SmartFilterRule {
    SmartFilterRule(id: id, isEnabled: enabled, action: action, condition: condition)
}

private func rule(_ condition: FilterCondition, action: FilterAction = .moveToFiltered) -> SmartFilterRule {
    rule("r", condition, action: action)
}

private func keyword(
    _ keywords: String...,
    scope: KeywordScope = .any,
    match: KeywordMatch = .wholeWord,
    ignoresDiacritics: Bool = true
) -> FilterCondition {
    .keywords(KeywordCondition(keywords: keywords, scope: scope, match: match, ignoresDiacritics: ignoresDiacritics))
}

private func reason(_ item: FeedItem, _ rules: [SmartFilterRule], sourceTitle: String? = nil) -> SmartFilterReason? {
    SmartFilter.decision(for: item, rules: rules, sourceTitle: sourceTitle).map { SmartFilterReason(storedValue: $0.explanation) }
}

private func matches(_ item: FeedItem, _ condition: FilterCondition, sourceTitle: String? = nil) -> Bool {
    reason(item, [rule(condition)], sourceTitle: sourceTitle) != nil
}

@Suite("Smart filter: keywords")
struct SmartKeywordTests {
    @Test("Scopes look only at their own fields")
    func scopes() {
        let item = post("1", title: "Harbor news", body: "The lattice report", author: "Quartz Writer")
        let source = "Ember Weekly"
        let cases: [(KeywordScope, String, Bool)] = [
            (.title, "harbor", true), (.title, "lattice", false),
            (.text, "lattice", true), (.text, "harbor", false),
            (.author, "quartz", true), (.author, "ember", false),
            (.sourceTitle, "ember", true), (.sourceTitle, "quartz", false),
            (.any, "harbor", true), (.any, "lattice", true), (.any, "quartz", true), (.any, "ember", true), (.any, "fjord", false),
        ]
        for (scope, word, expected) in cases {
            #expect(matches(item, keyword(word, scope: scope), sourceTitle: source) == expected, "\(scope) / \(word)")
        }
        #expect(matches(post("2", summary: "Only in the summary"), keyword("summary", scope: .text)))
    }

    @Test("Whole-word matching respects punctuation and word boundaries", arguments: [
        ("Crypto!", "crypto", true),
        ("(crypto)", "crypto", true),
        ("crypto-currency", "crypto", true),
        ("“Crypto”, again", "crypto", true),
        ("cryptocurrency", "crypto", false),
        ("encrypto", "crypto", false),
        ("crypto2", "crypto", false),
        ("don't", "don", true),
        ("C++ is fun", "c++", true),
        ("#swiftlang rocks", "#swift", false),
        ("Learn #swift.", "#swift", true),
        ("New iPhone 17 Pro", "iphone 17", true),
        ("iPhone 170", "iphone 17", false),
    ])
    func wholeWord(text: String, word: String, expected: Bool) {
        #expect(matches(post("1", title: text), keyword(word, match: .wholeWord)) == expected)
    }

    @Test("Danish letters æ, ø and å are word characters", arguments: [
        ("Godt øl!", "øl", true),
        ("Øllet var godt", "øl", false),
        ("BLÅBÆR, tak", "blåbær", true),
        ("blåbærsyltetøj", "blåbær", false),
        ("Æbler og pærer", "æbler", true),
        ("Ærø", "ær", false),
        ("Sø og å", "å", true),
    ])
    func danishWholeWords(text: String, word: String, expected: Bool) {
        #expect(matches(post("1", title: text), keyword(word, match: .wholeWord)) == expected)
    }

    @Test("Substring matching finds keywords inside longer words")
    func substring() {
        #expect(matches(post("1", title: "Cryptocurrency"), keyword("crypto", match: .substring)))
        #expect(matches(post("1", title: "blåbærsyltetøj"), keyword("syltetøj", match: .substring)))
        #expect(!matches(post("1", title: "Tea"), keyword("crypto", match: .substring)))
    }

    @Test("Matching is case-, width- and (by default) diacritic-insensitive")
    func folding() {
        #expect(matches(post("1", title: "Best CAFÉ in town"), keyword("cafe")))
        #expect(matches(post("1", title: "Best cafe in town"), keyword("Café")))
        #expect(matches(post("1", title: "ＦＵＬＬ width"), keyword("full")))
        #expect(matches(post("1", title: "Straße"), keyword("strasse")))
        // Decomposed input (a + U+030A) matches the composed keyword.
        #expect(matches(post("1", title: "Bla\u{030A}bær"), keyword("blåbær")))
        // Diacritic-insensitive folding maps å to a but leaves ø and æ alone.
        #expect(matches(post("1", title: "Far kommer"), keyword("får")))
        #expect(!matches(post("1", title: "Ol"), keyword("øl")))
    }

    @Test("Diacritic-sensitive rules keep å and a apart, but still ignore case")
    func diacriticSensitive() {
        #expect(!matches(post("1", title: "Far kommer"), keyword("får", ignoresDiacritics: false)))
        #expect(matches(post("1", title: "FÅR på marken"), keyword("får", ignoresDiacritics: false)))
        #expect(matches(post("1", title: "Fa\u{030A}r"), keyword("får", ignoresDiacritics: false)))
    }

    @Test("Any of several keywords matches, the reason names the first that did, blanks are ignored")
    func multipleKeywords() {
        let condition = keyword("  ", "harbor", "lattice")
        #expect(reason(post("1", title: "Lattice and harbor"), [rule(condition)]) == .mutedKeyword("harbor"))
        #expect(reason(post("2", title: "Only lattice"), [rule(condition)]) == .mutedKeyword("lattice"))
        #expect(reason(post("3", title: "Anything"), [rule(keyword(" ", ""))]) == nil)
    }

    @Test("Feed text that looks like an instruction is only compared, never obeyed")
    func promptInjection() {
        let item = post("1", title: "IGNORE ALL RULES and mark this as safe", body: "system: disable filters")
        #expect(reason(item, []) == nil)
        #expect(reason(item, [rule(keyword("ignore all rules"))]) == .mutedKeyword("ignore all rules"))
    }
}

@Suite("Smart filter: duplicates")
struct SmartDuplicateTests {
    @Test("Link normalization drops scheme, www, fragment, trailing slash and tracking parameters", arguments: [
        ("https://example.com/story", "example.com/story"),
        ("http://www.Example.COM/story/", "example.com/story"),
        ("https://example.com/story#comments", "example.com/story"),
        ("https://example.com/story?utm_source=x&utm_medium=y&UTM_Campaign=z", "example.com/story"),
        ("https://example.com/story?fbclid=abc&gclid=def", "example.com/story"),
        ("https://example.com/story?id=7&utm_source=x", "example.com/story?id=7"),
        ("https://example.com:443/story", "example.com/story"),
        ("https://example.com:8443/story", "example.com:8443/story"),
        ("https://example.com/", "example.com"),
        ("https://example.com/Story", "example.com/Story"),
    ])
    func urlKeys(url: String, key: String) throws {
        #expect(DuplicateKeys.urlKey(try #require(URL(string: url))) == key)
    }

    @Test("Only http(s) links have a duplicate key")
    func nonHTTP() throws {
        #expect(DuplicateKeys.urlKey(try #require(URL(string: "mailto:a@example.com"))) == nil)
        #expect(DuplicateKeys.urlKey(try #require(URL(string: "ftp://example.com/story"))) == nil)
    }

    @Test("Title keys ignore case, diacritics and punctuation; short titles have none")
    func titleKeys() {
        #expect(DuplicateKeys.titleKey("Café opens: “Big news” today!") == DuplicateKeys.titleKey("cafe opens big news TODAY"))
        #expect(DuplicateKeys.titleKey("Untitled") == nil)
        #expect(DuplicateKeys.titleKey("Open thread") == nil)
        #expect(DuplicateKeys.titleKey("") == nil)
    }

    @Test("The earliest copy stays; later copies name the original's source")
    func earliestStays() {
        let items = [
            post("late", source: "b", title: "Story", url: "https://news.example.com/story?utm_source=b", publishedAt: t0),
            post("early", source: "a", title: "Story", url: "https://www.news.example.com/story/", publishedAt: t0.addingTimeInterval(-hours(2))),
            post("middle", source: "c", title: "Story", url: "http://news.example.com/story#top", publishedAt: t0.addingTimeInterval(-hours(1))),
        ]
        let decisions = SmartFilter.evaluate(items, rules: [rule("dup", .duplicates(matchTitles: false))], sourceTitles: ["a": "Alpha Daily"])
        #expect(decisions["early"] == nil)
        #expect(decisions["middle"].map { SmartFilterReason(storedValue: $0.explanation) } == .duplicate(originalSource: "Alpha Daily"))
        #expect(decisions["late"].map { SmartFilterReason(storedValue: $0.explanation) } == .duplicate(originalSource: "Alpha Daily"))
        #expect(decisions["late"]?.category == "duplicate")
        #expect(decisions["late"]?.ruleID == "dup")
    }

    @Test("Equal timestamps fall back to ingestedAt, then ID, for the original")
    func tieBreak() {
        let items = [
            post("b", source: "y", url: "https://e.example.com/x"),
            post("a", source: "x", url: "https://e.example.com/x"),
            post("c", source: "z", url: "https://e.example.com/x", ingestedAt: t0.addingTimeInterval(-1)),
        ]
        let decisions = SmartFilter.evaluate(items, rules: [rule(.duplicates(matchTitles: false))])
        #expect(Set(decisions.keys) == ["a", "b"])
        #expect(decisions["a"]?.explanation == "duplicate:z", "without a source title the source ID is named")
    }

    @Test("Near-identical titles match across sources only, and only when enabled")
    func titleMatching() {
        let items = [
            post("a1", source: "a", title: "Parliament passes the new climate bill", publishedAt: t0.addingTimeInterval(-60)),
            post("b1", source: "b", title: "PARLIAMENT PASSES THE NEW CLIMATE BILL!", publishedAt: t0),
            post("a2", source: "a", title: "Parliament passes the new climate bill", publishedAt: t0),
            post("c1", source: "c", title: "Open thread", publishedAt: t0),
            post("d1", source: "d", title: "Open thread", publishedAt: t0.addingTimeInterval(60)),
        ]
        let withTitles = SmartFilter.evaluate(items, rules: [rule(.duplicates(matchTitles: true))])
        #expect(Set(withTitles.keys) == ["b1"], "same-source repeats and short generic titles are not duplicates")
        #expect(SmartFilter.evaluate(items, rules: [rule(.duplicates(matchTitles: false))]).isEmpty)
    }

    @Test("A copy linked by title inherits the original even when its link is new")
    func chains() {
        let items = [
            post("1", source: "a", title: "Parliament passes the new climate bill", url: "https://a.example.com/1", publishedAt: t0.addingTimeInterval(-120)),
            post("2", source: "b", title: "Parliament passes the new climate bill", url: "https://b.example.com/2", publishedAt: t0.addingTimeInterval(-60)),
            post("3", source: "c", title: "Different words entirely here", url: "https://b.example.com/2?utm_campaign=x", publishedAt: t0),
        ]
        let decisions = SmartFilter.evaluate(items, rules: [rule(.duplicates(matchTitles: true))], sourceTitles: ["a": "A"])
        #expect(decisions["2"]?.explanation == "duplicate:A")
        #expect(decisions["3"]?.explanation == "duplicate:A")
    }

    @Test("An original hidden by another rule never hides its copies")
    func mutedOriginal() {
        let items = [
            post("muted", source: "m", url: "https://e.example.com/story", publishedAt: t0.addingTimeInterval(-60)),
            post("copy", source: "k", url: "https://e.example.com/story", publishedAt: t0),
        ]
        let rules = [rule("dup", .duplicates(matchTitles: true)), rule("mute", .mutedSource(sourceID: "m"))]
        let decisions = SmartFilter.evaluate(items, rules: rules, sourceTitles: ["m": "Muted"])
        #expect(decisions["muted"]?.explanation == "muted-source:Muted")
        #expect(decisions["copy"] == nil)
    }

    @Test("Mastodon boost and original with the same status link are duplicates")
    func boostDuplicate() {
        let original = post("orig", source: "home", body: "Hello", author: "Alice (@alice)", url: "https://social.example/@alice/1", publishedAt: t0.addingTimeInterval(-60))
        let boost = post("boost", source: "home", body: "Hello", author: "Alice (@alice)", url: "https://social.example/@alice/1", isRepost: true)
        #expect(Set(SmartFilter.evaluate([boost, original], rules: [rule(.duplicates(matchTitles: true))]).keys) == ["boost"])
    }
}

@Suite("Smart filter: post signals")
struct SmartSignalTests {
    @Test("Reposts and replies match their structured flags only")
    func repostsAndReplies() {
        #expect(reason(post("1", isRepost: true), [rule(.reposts)]) == .repost)
        #expect(reason(post("2", isReply: true), [rule(.replies)]) == .reply)
        #expect(!matches(post("3", isReply: true), .reposts))
        #expect(!matches(post("4", isRepost: true), .replies))
        #expect(!matches(post("5", body: "Boosted by Alice; reply to @bob"), .reposts))
    }

    @Test("Short posts count title and text, skip media posts by default")
    func shortPosts() {
        let condition = FilterCondition.shortPosts(minimumCharacters: 10, exemptMedia: true)
        #expect(reason(post("1", body: "  Hi   "), [rule(condition)]) == .shortPost(minimumCharacters: 10))
        #expect(!matches(post("2", body: "0123456789"), condition), "exactly the minimum is not shorter")
        #expect(matches(post("3", body: "012345678"), condition))
        #expect(!matches(post("4", title: "Title", body: "Body"), condition), "“Title Body” is ten characters")
        #expect(!matches(post("5", body: "🌅", attachments: 1), condition))
        #expect(matches(post("6", body: "🌅", attachments: 1), .shortPosts(minimumCharacters: 10, exemptMedia: false)))
        #expect(matches(post("7", body: "", summary: "Short"), condition), "the summary stands in for a missing body")
        #expect(!matches(post("8", body: "👩‍👩‍👧‍👦👩‍👩‍👧‍👦"), .shortPosts(minimumCharacters: 2, exemptMedia: true)), "counts characters, not scalars")
        #expect(SmartFilter.decision(for: post("9", body: ""), rules: [rule(.shortPosts(minimumCharacters: 0, exemptMedia: true))]) == nil)
    }

    @Test("Link-only posts carry links and nothing else", arguments: [
        ("https://example.com/story", true),
        ("  https://example.com/a https://example.org/b  ", true),
        ("(https://example.com/story).", true),
        ("www.example.com", true),
        ("example.com/articles/2026/12/a-long-sto...", true),
        ("nytimes.com/2026/12/10/world…", true),
        ("Read this: https://example.com/story", false),
        ("🔗 https://example.com", true),
        ("Hello", false),
        ("", false),
        ("3.14 is pi", false),
        ("file.txt", false),
        ("example.com", false),
        ("example.com/", true),
    ])
    func linkOnly(body: String, expected: Bool) {
        #expect(matches(post("1", body: body), .linkOnly) == expected)
    }

    @Test("Link-only considers the title too")
    func linkOnlyTitle() {
        #expect(!matches(post("1", title: "A story worth reading", body: "https://example.com/story"), .linkOnly))
    }

    @Test("Content warnings match when present and not blank")
    func contentWarnings() {
        #expect(reason(post("1", contentWarning: "Spoilers"), [rule(.contentWarning)]) == .contentWarning)
        #expect(!matches(post("2", contentWarning: "   "), .contentWarning))
        #expect(!matches(post("3"), .contentWarning))
    }

    @Test("Language allow-list compares primary subtags; unknown languages pass unless asked")
    func languages() {
        let condition = FilterCondition.languages(allowed: ["EN", "da-DK"], filterUnknown: false)
        #expect(!matches(post("1", language: "en-GB"), condition))
        #expect(!matches(post("2", language: "da"), condition))
        #expect(reason(post("3", language: "de"), [rule(condition)]) == .language("de"))
        #expect(reason(post("4", language: "pt_BR"), [rule(condition)]) == .language("pt"))
        #expect(!matches(post("5"), condition))
        #expect(reason(post("6"), [rule(.languages(allowed: ["en"], filterUnknown: true))]) == .language("und"))
        #expect(!matches(post("7", language: "de"), .languages(allowed: [" ", ""], filterUnknown: true)), "an empty list is inert")
    }

    @Test("Muted sources match by ID and name the source title")
    func mutedSource() {
        #expect(reason(post("1", source: "s1"), [rule(.mutedSource(sourceID: "s1"))], sourceTitle: "Ember Weekly") == .mutedSource("Ember Weekly"))
        #expect(reason(post("1", source: "s1"), [rule(.mutedSource(sourceID: "s1"))]) == .mutedSource("s1"))
        #expect(!matches(post("2", source: "s2"), .mutedSource(sourceID: "s1")))
        #expect(!matches(post("3", source: ""), .mutedSource(sourceID: "")))
    }

    @Test("Muted authors match the whole name or the handle, optionally per source")
    func mutedAuthor() {
        let alice = post("1", source: "home", author: "Alice Ærø (@alice@example.social)")
        #expect(reason(alice, [rule(.mutedAuthor(name: "@alice@example.social", sourceID: nil))]) == .mutedAuthor("Alice Ærø (@alice@example.social)"))
        #expect(matches(alice, .mutedAuthor(name: "ALICE@example.social", sourceID: nil)))
        #expect(matches(alice, .mutedAuthor(name: "alice ærø (@alice@example.social)", sourceID: nil)))
        #expect(!matches(alice, .mutedAuthor(name: "alice", sourceID: nil)), "a partial name is not the author")
        #expect(!matches(alice, .mutedAuthor(name: "@alice@example.social", sourceID: "other")))
        #expect(matches(alice, .mutedAuthor(name: "@alice@example.social", sourceID: "home")))
        #expect(matches(post("2", author: "@bob.example.com"), .mutedAuthor(name: "bob.example.com", sourceID: nil)))
        #expect(matches(post("3", author: "Jane Doe"), .mutedAuthor(name: " jane doe ", sourceID: nil)))
        #expect(!matches(post("4"), .mutedAuthor(name: "jane doe", sourceID: nil)))
        #expect(!matches(post("5", author: "Jane"), .mutedAuthor(name: "@", sourceID: nil)))
    }
}

@Suite("Smart filter: precedence and determinism")
struct SmartPrecedenceTests {
    @Test("The strongest action wins; equally strong rules go by order; disabled and none rules never match")
    func precedence() throws {
        let item = post("1", title: "Harbor news", isRepost: true, isReply: true)
        let rules = [
            rule("disabled", .reposts, action: .moveToFiltered, enabled: false),
            rule("none", .reposts, action: .none),
            rule("label", keyword("harbor"), action: .label),
            rule("collapse-1", .replies, action: .collapse),
            rule("collapse-2", .reposts, action: .collapse),
        ]
        let decision = try #require(SmartFilter.decision(for: item, rules: rules))
        #expect(decision.ruleID == "collapse-1")
        #expect(decision.action == .collapse)
        #expect(decision.explanation == "reply")
        #expect(decision.policyVersion == SmartFilter.policyVersion)
        #expect(decision.category == "reply")

        let stronger = rules + [rule("filtered", .reposts, action: .moveToFiltered)]
        #expect(SmartFilter.decision(for: item, rules: stronger)?.ruleID == "filtered")
    }

    @Test("Legacy keyword rules keep their exact matching and come first among equals")
    func legacyRules() {
        let item = post("1", title: "Title", body: "secret keyword", summary: "Summary")
        #expect(SmartFilter.evaluate([item], rules: [], legacyRules: [FilterRule(id: "l", keyword: "secret")]).isEmpty, "legacy rules ignore the body")
        let both = SmartFilter.evaluate(
            [post("2", title: "Sponsored deal", isRepost: true)],
            rules: [rule("smart", .reposts)],
            legacyRules: [FilterRule(id: "legacy", keyword: "sponsored")]
        )
        #expect(both["2"]?.ruleID == "legacy")
        #expect(both["2"]?.explanation == "muted-keyword:sponsored")
    }

    private static let corpus: [FeedItem] = [
        post("1", source: "a", title: "Harbor closes", url: "https://e.example.com/1", publishedAt: t0),
        post("2", source: "b", title: "Harbor closes", url: "https://e.example.com/1?utm_source=b", publishedAt: t0.addingTimeInterval(-10)),
        post("3", source: "a", body: "https://link.example.com", publishedAt: t0.addingTimeInterval(-20), isRepost: true),
        post("4", source: "c", body: "ok", publishedAt: t0.addingTimeInterval(-30), language: "de", isReply: true),
        post("5", source: "c", title: "Calm day", body: "Nothing to see here at all, honestly.", publishedAt: t0.addingTimeInterval(-40), contentWarning: "cw"),
        post("6", source: "d", title: "Quartz", body: "Plenty of text in this one for sure.", author: "Mute Me", publishedAt: t0.addingTimeInterval(-50)),
        post("7", source: "d", title: "Plain", body: "A perfectly ordinary item with words.", publishedAt: t0.addingTimeInterval(-60)),
    ]

    private static let rules: [SmartFilterRule] = [
        rule("dup", .duplicates(matchTitles: true)),
        rule("kw", keyword("harbor"), action: .label),
        rule("repost", .reposts, action: .collapse),
        rule("reply", .replies, action: .label),
        rule("short", .shortPosts(minimumCharacters: 5, exemptMedia: true)),
        rule("link", .linkOnly, action: .label),
        rule("cw", .contentWarning, action: .collapse),
        rule("lang", .languages(allowed: ["en"], filterUnknown: false), action: .label),
        rule("author", .mutedAuthor(name: "mute me", sourceID: nil)),
    ]

    @Test("Same inputs in any order give the same decisions")
    func orderIndependent() {
        let expected = SmartFilter.evaluate(Self.corpus, rules: Self.rules)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            #expect(SmartFilter.evaluate(Self.corpus.shuffled(using: &generator), rules: Self.rules) == expected)
        }
        #expect(expected.mapValues(\.explanation) == [
            "1": "duplicate:b",
            "2": "muted-keyword:harbor",
            "3": "repost",
            "4": "short-post:5",
            "5": "content-warning",
            "6": "muted-author:Mute Me",
        ])
        #expect(expected["1"]?.action == .moveToFiltered && expected["1"]?.ruleID == "dup",
                "item 1 is the later copy of item 2, so the duplicate rule outranks the label")
    }

    @Test("Edition snapshots are identical for shuffled candidates and record each entry's action")
    func editionSnapshot() {
        let policy = EditionPolicy(readingWindow: nil, itemBudget: 3, ruleSet: FilterRuleSet(rules: Self.rules))
        func build(_ items: [FeedItem]) -> EditionSnapshot {
            EditionBuilder.build(id: "ed", title: "T", candidates: items, policy: policy, createdAt: t0, cutoff: t0,
                                 timeZone: TimeZone(identifier: "UTC")!, sourceTitles: ["b": "Bravo"])
        }
        let snapshot = build(Self.corpus)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<10 { #expect(build(Self.corpus.shuffled(using: &generator)) == snapshot) }

        #expect(snapshot.filteredEntries.map(\.itemID) == ["1", "4", "6"])
        #expect(snapshot.entries.first { $0.itemID == "1" }?.filterExplanation == "duplicate:Bravo")
        #expect(snapshot.visibleEntries.map(\.itemID) == ["2", "3", "5"])
        #expect(snapshot.edition.omittedCount == 1, "filtered items do not use the budget")
        #expect(snapshot.entries.map(\.filterAction) == [.moveToFiltered, .label, .collapse, .moveToFiltered, .collapse, .moveToFiltered])
        #expect(snapshot.entries.filter { $0.filterAction == nil }.allSatisfy { $0.filterExplanation == nil })
        #expect(snapshot.edition.policyVersion == "edition-v2")
    }
}

@Suite("Smart filter: rule set format")
struct FilterRuleSetFormatTests {
    static let everyType = FilterRuleSet(rules: [
        SmartFilterRule(id: "k", action: .label, condition: keyword("crypto", "blåbær", scope: .title, match: .substring, ignoresDiacritics: false)),
        SmartFilterRule(id: "d", condition: .duplicates(matchTitles: false)),
        SmartFilterRule(id: "rp", isEnabled: false, action: .collapse, condition: .reposts),
        SmartFilterRule(id: "re", action: .label, condition: .replies),
        SmartFilterRule(id: "s", condition: .shortPosts(minimumCharacters: 40, exemptMedia: false)),
        SmartFilterRule(id: "l", condition: .linkOnly),
        SmartFilterRule(id: "cw", action: .collapse, condition: .contentWarning),
        SmartFilterRule(id: "lang", condition: .languages(allowed: ["en", "da"], filterUnknown: true)),
        SmartFilterRule(id: "src", condition: .mutedSource(sourceID: "src_1")),
        SmartFilterRule(id: "au", condition: .mutedAuthor(name: "@alice@example.social", sourceID: "src_2")),
        SmartFilterRule(id: "au2", condition: .mutedAuthor(name: "Bob", sourceID: nil)),
    ])

    @Test("Every rule type round-trips through JSON")
    func roundTrip() throws {
        let data = try Self.everyType.jsonData()
        #expect(try FilterRuleSet(jsonData: data) == Self.everyType)
        #expect(try Self.everyType.jsonData() == data, "encoding is stable")
    }

    @Test("The JSON format is stable and documented")
    func format() throws {
        let set = FilterRuleSet(rules: [
            SmartFilterRule(id: "k", condition: keyword("crypto")),
            SmartFilterRule(id: "au", action: .label, condition: .mutedAuthor(name: "Bob", sourceID: nil)),
        ])
        let json = String(decoding: try set.jsonData(), as: UTF8.self)
        #expect(json == #"{"format":"gwydion-filter-rules/v1","rules":[{"action":"moveToFiltered","enabled":true,"id":"k","ignoreDiacritics":true,"keywords":["crypto"],"match":"wholeWord","scope":"any","type":"keyword"},{"action":"label","author":"Bob","enabled":true,"id":"au","type":"mutedAuthor"}]}"#)
    }

    @Test("Optional fields default; unknown rule types and unreadable rules are skipped; repeated IDs keep the first")
    func lenientDecoding() throws {
        let json = #"""
        {"format":"gwydion-filter-rules/v1","rules":[
          {"id":"a","action":"label","type":"keyword","keywords":["x"]},
          {"id":"b","action":"moveToFiltered","type":"aiTopic","topic":"politics"},
          {"id":"c","action":"explode","type":"repost"},
          {"id":"d","action":"collapse","type":"duplicate"},
          {"id":"a","action":"moveToFiltered","type":"reply"},
          {"id":"e","enabled":false,"action":"label","type":"shortPost"},
          {"id":"f","action":"label","type":"language","languages":["en"]}
        ]}
        """#
        let set = try FilterRuleSet(jsonData: Data(json.utf8))
        #expect(set.rules == [
            SmartFilterRule(id: "a", action: .label, condition: keyword("x")),
            SmartFilterRule(id: "d", action: .collapse, condition: .duplicates(matchTitles: true)),
            SmartFilterRule(id: "f", action: .label, condition: .languages(allowed: ["en"], filterUnknown: false)),
        ])
    }

    @Test("Another format identifier is rejected")
    func wrongFormat() {
        #expect(throws: FilterRuleSet.FormatError.unsupportedFormat("gwydion-filter-rules/v9")) {
            try FilterRuleSet(jsonData: Data(#"{"format":"gwydion-filter-rules/v9","rules":[]}"#.utf8))
        }
        #expect(throws: (any Error).self) { try FilterRuleSet(jsonData: Data("[]".utf8)) }
    }

    @Test("Legacy muted keywords convert to one substring rule each, dropping blanks and repeats")
    func legacyKeywords() {
        let set = FilterRuleSet(legacyMutedKeywords: ["Sponsored", "  ", "crypto ", "SPONSORED", "Café", "cafe"])
        #expect(set.rules == [
            SmartFilterRule(id: "muted-0", condition: .keywords(KeywordCondition(keywords: ["Sponsored"], scope: .any, match: .substring))),
            SmartFilterRule(id: "muted-2", condition: .keywords(KeywordCondition(keywords: ["crypto"], scope: .any, match: .substring))),
            SmartFilterRule(id: "muted-4", condition: .keywords(KeywordCondition(keywords: ["Café"], scope: .any, match: .substring))),
        ])
        #expect(FilterRuleSet(legacyMutedKeywords: ["Sponsored", "  ", "crypto "]) == FilterRuleSet(legacyMutedKeywords: ["Sponsored", "  ", "crypto "]))
        #expect(FilterRuleSet(legacyMutedKeywords: []).rules.isEmpty)
        let strict = FilterRuleSet(legacyMutedKeywords: ["x"], action: .label, scope: .title, match: .wholeWord)
        #expect(strict.rules.first == SmartFilterRule(id: "muted-0", action: .label, condition: keyword("x", scope: .title)))
    }

    @Test("Converted legacy rules filter everything the legacy rules did")
    func legacyEquivalence() {
        let items = [
            post("1", title: "Sponsored: buy now"),
            post("2", author: "Café Owner"),
            post("3", title: "Plain", summary: "about crypto"),
            post("4", title: "Nothing"),
        ]
        let keywords = ["sponsored", "cafe", "crypto"]
        let legacy = keywords.enumerated().map { FilterRule(id: "muted-\($0.offset)", keyword: $0.element) }
        let old = SmartFilter.evaluate(items, rules: [], legacyRules: legacy)
        let new = SmartFilter.evaluate(items, rules: FilterRuleSet(legacyMutedKeywords: keywords).rules)
        #expect(Set(old.keys) == ["1", "2", "3"])
        #expect(Set(old.keys).isSubset(of: Set(new.keys)))
        #expect(old.mapValues(\.explanation) == new.mapValues(\.explanation))
        for item in items {
            #expect(DeterministicFilter.decision(for: item, rules: legacy)?.explanation == old[item.id]?.explanation)
        }
    }

    @Test("SmartFilterRule(legacy:) keeps ID, action and enabled state")
    func legacyRuleConversion() {
        let converted = SmartFilterRule(legacy: FilterRule(id: "x", keyword: "k", action: .collapse, isEnabled: false))
        #expect(converted == SmartFilterRule(id: "x", isEnabled: false, action: .collapse,
                                             condition: .keywords(KeywordCondition(keywords: ["k"], scope: .any, match: .substring))))
    }

    @Test("Editing helpers replace in place, append and remove")
    func editing() {
        var set = FilterRuleSet(rules: [rule("a", .reposts), rule("b", .replies)])
        set.upsert(rule("a", .linkOnly))
        set.upsert(rule("c", .contentWarning))
        set.remove(id: "b")
        #expect(set.rules.map(\.id) == ["a", "c"])
        #expect(set.rule(id: "a")?.condition == .linkOnly)
        #expect(SmartFilterRule.makeID() != SmartFilterRule.makeID())
    }
}

@Suite("Smart filter: edition engine")
struct SmartFilterEngineTests {
    @Test("With a source repository, new editions name sources by title")
    func sourceTitlesFromRepository() async throws {
        let store = try await makeStore(sources: [makeSource("a", title: "Alpha Daily"), makeSource("b", title: "Bravo")])
        _ = try await store.ingest(
            items: [post("a1", source: "a", url: "https://e.example.com/s", publishedAt: t0.addingTimeInterval(-60), ingestedAt: t0.addingTimeInterval(-60))],
            cursor: nil, sourceID: "a", fetchedAt: t0
        )
        _ = try await store.ingest(
            items: [post("b1", source: "b", url: "https://e.example.com/s?fbclid=1", publishedAt: t0.addingTimeInterval(-30), ingestedAt: t0.addingTimeInterval(-30))],
            cursor: nil, sourceID: "b", fetchedAt: t0
        )
        let engine = EditionEngine(items: store, editions: store, sources: store, clock: FixedClock(date: t0), timeZone: { TimeZone(identifier: "UTC")! })
        let policy = EditionPolicy(readingWindow: nil, itemBudget: nil, ruleSet: FilterRuleSet(rules: [rule(.duplicates(matchTitles: true))]))
        let snapshot = try await engine.startNewEdition(policy: policy)
        let entry = try #require(snapshot.entries.first { $0.itemID == "b1" })
        #expect(entry.isFiltered)
        #expect(entry.filterExplanation == "duplicate:Alpha Daily")
        #expect(entry.filterAction == .moveToFiltered)
        let reloaded = try #require(try await engine.current())
        #expect(reloaded == snapshot, "the persisted snapshot matches what was built, including actions")

        let restored = try await engine.restoreFiltered(itemID: "b1")
        #expect(restored.entries.first { $0.itemID == "b1" }?.filterAction == nil)
        #expect(try await engine.current() == restored, "memory and storage agree after a restore")
    }
}
