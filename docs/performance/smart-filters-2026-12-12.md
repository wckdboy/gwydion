# Smart filter evaluation: 12 December 2026 (issue #17)

Measured with the opt-in `SmartFilterPerformanceBaselineTests` (synthetic, deterministic fixtures) in a
**release** build: `GWYDION_PERF=1 swift test -c release --filter SmartFilterPerformanceBaselineTests`.
`scripts/perf_baseline.sh` also runs it, because its filter matches the suite's type name. The figures
come from a Mac, not a phone.

- **Machine:** Mac mini (Mac17,16), Apple M5 Pro, 18 cores, macOS 27.2.1, Swift 6.4.2. **Not idle:**
  other processes (a JVM and an iOS simulator) were using several cores, so these numbers are noisy.
- **Fixture:** 5,000 items from 50 sources. Two thirds are articles (8-word title, 120-word body); one
  third are social posts (no title, 40-word body). The vocabulary includes `blåbær`, `øl`, `æble`,
  `café` and `straße`, so most bodies contain non-ASCII text and diacritics. Every item has a link
  with `utm_source`; 1 in 7 is a repost, 1 in 11 a reply, 1 in 29 has a content warning, and the
  language cycles through en/da/de/none.
- **Rules:** 50. There are 38 keyword rules with two keywords each, covering every scope, whole-word
  and substring matching, and diacritic-sensitive and -insensitive rules. The rest are one each of
  duplicate (links and titles), repost, reply, short post, link-only, content warning and language,
  plus three muted sources and two muted authors.
- **Samples:** 7 evaluations per run. The median is reported.

| Measurement | Result | Budget |
|---|---|---|
| `SmartFilter.evaluate`, 5,000 items × 50 rules | **43–55 ms** median across runs (max 60 ms) | well under 100 ms on a Mac ✓ |

## How it stays fast

- All keywords of all rules go into one Aho-Corasick automaton over folded UTF-8 bytes. Each field is
  scanned once, however many keywords there are. A field is scanned once more only when it contains
  diacritics and both diacritic-sensitive and -insensitive rules exist.
- Folding is locale-independent. It lowercases ASCII bytes directly and caches the fold of each
  non-ASCII scalar. Combining sequences use the slower whole-string Foundation path.
- A summary that is the start of the body is not scanned separately.
- Rules that don't scan text run first. A rule is skipped as soon as it can no longer beat the best
  match so far. This doesn't change the result: the winner is always the strongest action, and among
  equal actions the earliest rule.

The first version, which searched each keyword separately with `memmem`, took 349 ms.

## Not yet measured

- On-device timing on a reference iPhone.
- A larger rule set (hundreds of rules). Text scanning doesn't grow with the number of keywords; the
  other rule types cost a little per item each.
