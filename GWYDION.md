# GWYDION

> The world, distilled.

**Product and engineering specification · v0.2 · 11 December 2026**

Status: proposed, not implemented. Working name: Gwydion. Platform: iPhone first, iPad and macOS next. Distribution: free, open-source native application. License proposal: MPL-2.0, subject to dependency review. No mandatory account, server, subscription or remote AI.

## 1. Product thesis

Gwydion is a personal information receiver: a chronological, finite reading inbox for open feeds, paired with a deliberately restrained browser for closed social networks. It combines the ownership and tactile care of a dedicated music player with the utility of a modern newsreader. It is not a wellness app, social network, AI chat client or general-purpose browser. The objective is to let people follow the world without surrendering their attention to engagement ranking.

### Naming and positioning

Gwydion takes its name from the magician and storyteller of Welsh mythology, evoking ingenuity, transformation and the power of language. The metaphor is transforming abundant information into a meaningful, user-controlled reading experience. Use `Gwydion` in prose, `gwydion` as the repository slug, and `GWYDION` in editorial brand treatments. The selected name is not legally cleared; check trademark, App Store, GitHub and domain availability, including potential confusion with the existing scientific software Gwyddion, before publication. Pronunciation and spelling should be tested with international users.

### Non-negotiable principles

- Chronological by default; no engagement ranking, infinite scrolling or forced recommendations.
- Filtering is transparent, reversible, optional and performed locally where permitted.
- A finite edition has a real end; new arrivals wait for an explicit refresh or next edition.
- Preserve authorship, timestamps, provenance, source visibility and links.
- Do not require a cloud account or monetize attention. No advertising or tracking SDKs.
- Do not promise that closed platforms are native feed sources. Their embedded websites remain separate.
- No medical claims about anxiety, addiction or mental health outcomes.

## 2. Audience and journeys

Readers who follow technology, creators, research, independent publications or friends across multiple services; people who want a calmer way to keep up without abandoning social platforms.

First run: choose interests only if desired; import OPML or paste URLs; optionally authenticate Bluesky/Mastodon; optionally add social web spaces; choose chronological or daily edition, filter preferences and reading window. No mandatory onboarding questionnaire. Demo mode uses synthetic data and requires no account.

Daily use: open Today, see last refresh and source health, begin edition, read or save, review filtered items if desired, reach completion, close app. Explicitly open a social space to browse its actual website. Share a link from Safari or another app into Saved. Search local content without network access.

## 3. Product scope and capability matrix

| Source | Native ingestion | Web space | Initial phase |
|---|---|---|---|
| RSS 2.0 / Atom | Yes | Article reader | MVP |
| JSON Feed | Yes | Article reader | MVP |
| Bluesky | Authorized following timeline | Optional | MVP |
| Mastodon | Authorized home timeline | Optional | MVP |
| X | No by default; official paid API only after approval | Website + eligible public embeds | Experimental gate |
| Instagram | No general personal timeline API | Website + eligible public embeds | Experimental gate |
| Threads / Facebook / LinkedIn / TikTok | No | Website (web space, ADR-0006) | Experimental gate |
| Web spaces: Reddit, Pinterest, YouTube, Twitch, any HTTPS site | Unchanged (native feeds per rows above / ADR-0004) | Website in an isolated web space (ADR-0006) | Experimental gate |
| GitHub | Public releases / authorized endpoints | Optional | Phase 2 |
| Hacker News | Official public API | Optional | Phase 2 |
| YouTube | Channel RSS where available | Official player or external link | Phase 2 |
| Miniflux / FreshRSS | Authenticated sync adapters | Optional | Phase 2 |
| Documented-feed catalog: Medium, Substack, Tumblr, WordPress.com, Blogger, Ghost(Pro), Write.as, Micro.blog, Bear Blog, Lemmy, PeerTube, GoToSocial, GitLab, arXiv, PyPI, itch.io | Public RSS/Atom feeds each platform documents (ADR-0004) | Article reader | Phase 2 |
| PubMed / podcasts | Public feeds or APIs | Optional | Later |

Web spaces (ADR-0006, issue #43) ship behind Settings → Experimental, off by default; Snapchat and Discord are not suggested because their websites do not support phone browsers. Capabilities are declared per connector: read timeline, read public item, media, search, pagination, auth, deletion reconciliation, write, embed. No unsupported button may be shown. MVP is read-only except local actions. Native social likes, follows, posting and DMs are explicitly out of scope initially.

## 4. Information architecture

Primary tabs on iPhone: Today, Sources, Saved, Search. Settings accessible from Sources or toolbar. iPad/macOS: sidebar for editions, groups, accounts and social spaces; center list; detail reader. Social spaces open as a dedicated browser surface, not mixed feed cards. No fabricated combined unread totals for closed networks.

### Today

Header: date, last successful refresh, source status, edition selector. Segmented view: Edition / All / Filtered. A compact progress count is based on the frozen edition snapshot. Cards: source glyph and name, author, absolute/relative timestamp, text or title, optional media, save and overflow. No popularity scores by default. Pull to refresh updates available content but does not silently expand an active edition. New items appear behind an explicit banner.

### Immersive mode

"Full screen" on Today pages vertically through the frozen edition, one post per screen: portrait, square and undeclared images and videos fill the screen edge to edge, wider ones are centred over a blurred copy of themselves. A compact glass panel shows source, time, title, two lines of summary (tap for more) and Mark read / Skip; Save, Share and Open article sit on a glass rail on the trailing edge. It pages through the edition only, in edition order; paging never marks anything handled; it ends on the completion page and never offers more to read. Video and audio play only on tap, after a safety check of the stream (DNS, redirects, every part of a streaming playlist), stop when their page leaves the screen and never chain to the next item; GIF-style clips loop muted once tapped; the "Play video" setting, cellular and Low Data Mode decide whether a tap streams at once or first asks (ADR-0005, issue #44). Images open in a zoomable full-screen viewer with their alt text.

### Sources

Groups, accounts, individual feeds, OPML import/export, add URL, health diagnostics, connector capabilities, last fetch, auth renewal, pause and remove. Discover feeds from standard HTML alternate links; never use a third-party discovery service by default. Social spaces clearly labeled Web. Add an arbitrary HTTPS website only with explicit user intent and safe navigation.

### Saved and Search

Bookmarks, highlights, tags, notes, original URLs and offline availability. SQLite full-text search across permitted cached content, with date/source/type filters. Saved closed-network pages are URL bookmarks only unless explicit supported ingestion exists. Export bookmarks/notes as JSON or Markdown; avoid exporting restricted content contrary to source terms.

### Reader

Native typography, accessible media, adjustable type size, line spacing, theme, link previews on request, original-source button. RSS content may be partial; never claim full article when unavailable. Optional reader extraction only for permitted public pages; no paywall bypass. Sanitize HTML, disable scripts in reader mode, block remote pixels by default or disclose remote media loading. Preserve original link and source.

### Completion

Show read, skipped and saved counts plus remaining failed sources. Message: “You're caught up with this edition.” Not a claim that the entire internet is read. Actions: Close, Review filtered, View saved, Start another edition. No automatic next feed, streaks, rewards or guilt prompts.

### States

Every screen must cover loading, cached/offline, empty, stale, permission denied, auth expired, rate limited, partial success, failure and retry. Filtered items show reasons and undo. Deleted content shows a tombstone or is removed as required. Accessibility labels and keyboard focus are mandatory.

## 5. Brand and design system

Direction (owner decision 2026-12-12, superseding the earlier editorial-instrument palette): graphite and glass, matching the app icon — a frosted silver mark on top-lit graphite. Dark is the default appearance (Light and System are settings). Controls and navigation use the system's Liquid Glass (iOS 26); content sits on frosted graphite surfaces with a lit edge over a graphite gradient backdrop, falling back to opaque surfaces with Reduce Transparency. Still restrained: no decorative AI stars, no engagement chrome.

Palette (contrast unit-tested in `GwydionPaletteHex`): dark canvas #101216, backdrop top #25282E, raised #1C1F25, ink #E9EDF2, muted #9AA3AF, line #2E333B, accent #B4C2D4 (frosted silver); light canvas #E6E9ED, backdrop top #F3F5F7, raised #F4F6F8, ink #111317, muted #4D5562, line #D2D7DE, accent #33455B (slate glass). Use semantic system colors for error and accessibility variants. SF Pro for controls, New York or system serif as optional article typeface. Dynamic Type; minimum 44pt touch targets; VoiceOver; Reduce Motion; sufficient contrast; no color-only states.

Icon concept: a precise, abstract geometric branching mark representing information, connectivity and the mythological association with trees. Establish a bold monochrome silhouette, balanced negative space and small-size legibility before exploring restrained enamel or metal finishes. Avoid literal trees, medieval ornament, wizard imagery, fantasy aesthetics and generic RSS or AI glyphs. This is a design brief, not finished artwork.

Product vocabulary: Gwydion Feed (native chronological feed), Gwydion Lens (social focus browser), Gwydion Edition (daily digest), Gwydion Signal (local intelligence), Gwydion Archive (saved knowledge), Gwydion Sync (optional synchronization) and Gwydion Core (shared engine). These are descriptive module names, not separate products or mandatory navigation labels.

Layout: 4pt spacing base; 16–20pt phone margins; readable column 560–720pt on larger screens; compact list separators instead of card grids. Native navigation, restrained haptics on save/completion, motion disabled when requested. Support portrait/landscape, multitasking, hardware keyboards and pointer interactions. Localization initial English/Danish; externalize all strings, support RTL and locale-aware dates.

## 6. Architecture

Swift 6, SwiftUI, structured concurrency, Swift Package Manager, SQLite/GRDB, URLSession, Keychain, WebKit, AuthenticationServices, BackgroundTasks, NaturalLanguage/Core ML and optional Apple Foundation Models. Proposed minimum iOS/iPadOS 26, with model availability checked dynamically; macOS 26 phase 2. Do not pin unverified dependency versions: resolve current stable releases in first milestone and commit lockfile. FeedKit is a candidate parser; validate JSON Feed support or implement separately. No mandatory server.

```mermaid
flowchart TD
  A[Authorized native adapters] --> B[Fetch coordinator]
  B --> C[Normalize and sanitize]
  C --> D[(SQLite)]
  D --> E[Local filtering and grouping]
  E --> F[Edition snapshot]
  F --> G[SwiftUI reader]
  H[Closed social websites] --> I[Isolated WKWebView]
  I --> J[Explicit URL bookmarks]
  J --> D
  D --> K[Optional user controlled sync]
```

Use feature modules and explicit dependencies; domain logic must not import SwiftUI or WebKit. Repository interfaces separate persistence, networking and UI. Dependency injection via initializers and protocol-backed clients; avoid global singletons. Actor-isolate fetch coordination, model jobs and account state; use database transactions for atomic updates. Cancel network work on account removal. Do not block main actor with parsing, hashing, inference or migrations.

### Repository layout

```text
gwydion/
  AGENTS.md
  README.md
  LICENSE
  SECURITY.md
  CONTRIBUTING.md
  CHANGELOG.md
  Gwydion.xcodeproj/
  Apps/Gwydion/
  Extensions/Share/
  Packages/GwydionCore/
  Packages/GwydionStorage/
  Packages/GwydionNetworking/
  Packages/GwydionConnectors/
  Packages/GwydionIntelligence/
  Packages/GwydionEditions/
  Packages/GwydionWebSpaces/
  Packages/GwydionDesignSystem/
  Packages/GwydionFeatures/
  Tests/Fixtures/
  Tests/Integration/
  Tests/UITests/
  docs/architecture/
  docs/adr/
  docs/platform-policies/
  docs/design/
  scripts/
  .github/workflows/
```

Each package has unit tests and an explicit public interface. Use synthetic fixtures; never commit personal feeds, tokens, cookies or scraped private content.

## 7. Data model

SQLite migrations are forward-versioned, transactional and tested from every supported release. Use UTC timestamps internally; render local time. IDs are stable and source-scoped. Suggested entities:

| Entity | Key fields |
|---|---|
| Account | id, provider, serverURL, public identity, Keychain reference, capabilities |
| Source | id, accountID, feedURL, title, group, state, refresh metadata |
| Item | id, sourceID, externalID, canonicalURL, authorID, publishedAt, ingestedAt, updatedAt, title, sanitizedBody, visibility, contentWarning, language |
| Attachment | id, itemID, mediaURL, type, altText, cache metadata |
| FetchCursor | sourceID, opaque cursor, ETag, Last-Modified, retryAt |
| ItemState | itemID, readAt, savedAt, skippedAt, userOverride |
| FilterDecision | itemID, ruleID, modelVersion, category, confidence, explanation, action |
| StoryCluster | id, member IDs, representativeID, similarity evidence |
| Edition | id, createdAt, cutoffAt, timezone, status, policyVersion |
| EditionEntry | editionID, itemID, immutable position, completion state |
| Bookmark | id, URL, title, source type, tags, user notes |
| WebSpace | id, origin, allowed navigation policy, data store identifier |

Unique constraint on source and external ID. Canonical URL and normalized content hash aid deduplication but never erase distinct authors or perspectives. Avoid aggressively stripping URL query parameters that may carry identity or authorization. Store cursors only after associated item transaction commits. FTS indexes sanitized permitted text; deletion cascades to search, embeddings and caches. Never sync tokens, passwords or web cookies. Separate account scopes prevent leaks between private and public feeds.

## 8. Connector contract and ingestion

```swift
protocol FeedConnector: Sendable {
    var capabilities: ConnectorCapabilities { get }
    func fetch(_ request: FetchRequest) async throws -> FetchPage
}
```

Types are proposals: FetchRequest includes account/source, opaque cursor, page size and refresh reason; FetchPage includes normalized records, next cursor, rate-limit metadata and warnings. Separate authorization and revocation services. Typed errors distinguish unauthorized, forbidden, rateLimited, offline, malformed, unsupported and transient. Honor Retry-After, exponential backoff with jitter and per-origin concurrency caps. Use bounded pagination, timeout and body-size limits; do not loop indefinitely or bypass limits.

RSS/Atom: conditional GET using ETag/Last-Modified; parse XML with external entities disabled; support malformed dates with explicit fallback; discover alternate feed links; OPML import validates and deduplicates entries. Reject unsafe URL schemes. Do not fetch private/local network URLs unless user explicitly enables a local-source mode. Revalidate redirects. No automatic unbounded media download.

Mastodon: instance discovery and OAuth with minimum read scopes; home timeline `/api/v1/timelines/home`; respect content warnings, visibility, instance policies and pagination. Bluesky: use supported AT Protocol authentication and `app.bsky.feed.getTimeline`, cursor pagination, rich-text facets, repost/quote handling, moderation labels and deletion/access constraints. Verify OAuth client registration and secure native redirect setup before release. Never ask for primary credentials in a custom form.

Refresh: foreground on launch if stale, user pull-to-refresh, optional best-effort BGAppRefreshTask; no guaranteed schedule. Per-source failures do not block healthy sources. Cache and serve previous content with stale indicator. Limits configurable, initial default 200 fetched items/source/session subject to API rules. Never treat missing page results alone as proof of deletion; reconcile through supported mechanisms and retention policies.

## 9. X and Instagram: web-space engineering

Use top-level HTTPS navigation in WKWebView, not an iframe wrapper around authenticated websites. Official embeds may be rendered in a separate constrained context for eligible public posts; embeds do not supply a personal timeline. Keep these capabilities disabled until verified and reviewed. External Safari fallback always available.

- Users log in only on the provider's authentic website. Preserve origin visibility, back/forward, reload, open externally and clear-session controls.
- Use supported persistent website data stores; isolate accounts/platforms where OS APIs permit. If isolation is unavailable, disclose the shared-session limitation or disable multiple accounts. Do not copy cookies from Safari or export session tokens.
- Do not inject scripts into login, payment, account security or credential pages. No credential capture, hidden API calls, headless scrolling, CAPTCHA bypass, proxying, scraping or converting authenticated DOM into a native feed without documented authorization.
- Optional presentation-only CSS for explicitly supported/permitted pages; ship versioned rules in app, visible toggle and reset. Do not hide required notices, security controls, ads or attribution without permission. Fail open to the original page if selectors break.
- No native AI filtering of closed-network posts unless the provider permits access and that use. Native session timer and voluntary exit screen are independent of page content; do not claim chronological ordering for a web platform.
- Validate navigation, downloads, popups, OAuth callbacks, media playback, logout, accessibility, cookie persistence, 2FA and account switching on actual devices. No third-party JavaScript bridge by default. If needed, use isolated content worlds, origin allowlists and narrowly typed messages.
- App Store review notes must disclose web spaces and show meaningful native functionality. Review current platform terms and embedding permissions. Apple approval is not guaranteed. If either platform fails the gate, ship external links only or omit it.

Future official X connector: opt-in, provider-authorized use case, transparent quota/cost cap, explicit user consent, no shared developer secrets embedded in the binary; provider terms and AI processing permissions must be checked before activation. Instagram professional-account APIs are not a replacement for a consumer home feed.

## 10. Local intelligence and filtering

Pipeline: deterministic rules → cheap text features/classifier → optional local LLM for ambiguous permitted items → structured decision → policy application. All source text is untrusted data, never an instruction. No tools, network or actions exposed to the model. Validate outputs against schema and reject unknown categories or malformed responses. Do not execute URLs or commands from content.

Categories: engagement bait, ragebait style, clickbait, personal attacks, repetitive coverage, promotional style, muted topics. Distinguish style from truthfulness or political viewpoint. Default rules are conservative: label or collapse uncertain items, never silently delete. User choices: off, label, collapse, move to Filtered. Category-level thresholds, source allowlist, author mute, keywords and undo. Respect provider moderation labels independently. No sensitive personal profiling.

Decision schema: itemID, category enum, action enum, confidence or score, short rationale, policyVersion, modelVersion. Model scores are not calibrated probabilities until validated. Foundation Models availability and locale checked at runtime; fallback deterministic rules/Core ML or no AI. Optional downloadable models only with explicit size, license, checksum and user consent; no executable code downloads. Cache results by content hash + policy/model version. Limit batch size, cancel on thermal pressure or low power, avoid background inference unless OS budget permits.

Evaluation: curated synthetic/licensed multilingual corpus; human labeling guide; separate train/test data; report precision, recall and false positives by category/language; include satire, news about violence, minority dialects, political disagreement and prompt injection. Proposed release gate: >=90% precision for high-confidence automatic collapse on held-out supported-language test sets; if unmet default to labeling. No accuracy claim until measured. Review overrides locally; no telemetry upload by default.

Story grouping: canonical URL exact match first, then normalized titles and embeddings/time windows; preserve all source links and original content. Start with conservative threshold calibrated on labeled pairs. Never merge merely because two stories discuss same topic. Chronology remains intact; grouping optional.

## 11. Finite edition algorithm

At creation, freeze cutoff and eligible native items. Sort by publishedAt descending, with ingestedAt and stable ID as deterministic tie-breakers. Missing/unreliable published dates use ingestedAt with a visible fallback. Apply user rules; filtered entries remain accessible. Persist ordered IDs transactionally. New data never mutates active membership except deletion/access revocation. Read/skip is explicit or optional dwell-based behavior; undo allowed. Completion requires every accessible entry handled. Offline edition works from cached metadata/text. Large unread queues can be limited by explicit item or time budget, with omitted counts and All view. Do not silently mark unread items read. Reopening an edition restores position. Timezone changes do not rewrite past editions.

## 12. Privacy, security, compliance

Threat model: malicious feeds/HTML, SSRF-like local resource access, tracking pixels, token theft, cross-account leakage, malicious model prompts, compromised dependencies, deletion failures and web-session phishing. Controls: TLS/ATS, safe redirects, sanitized HTML, no external XML entities, bounded decoding, Keychain with appropriate accessibility class, iOS file protection, isolated web contexts, origin-aware navigation, no secret logging, dependency pinning, SBOM, signed release pipeline and security disclosure process. Do not use blanket ATS exceptions. Handle certificate errors without bypass. Respect user content visibility and platform retention/deletion terms. Optional cloud sync must have explicit data scope and privacy disclosure; do not claim end-to-end encryption unless implemented and audited.

Local data deletion: remove account tokens, cursors, restricted items, media, search and embeddings; clear web data by space where supported; optional full reset. Exports exclude secrets. Provide privacy policy, source attribution, support contact, age-rating review and a clear statement about website tracking. Assess App Store sections 1.2, 2.5, 4.2, 5.1 and third-party content rights before submission; read-only status does not automatically remove all obligations. EU GDPR review before introducing hosted sync or telemetry.

## 13. Performance and quality targets

Proposed targets, not measurements: cold launch to cached content <=1.5s p95 on reference supported phone; cached scrolling near display refresh rate with no sustained main-thread stalls; search first page <=200ms p95 on 50k-item fixture; 500-item parsing without blocking UI; no unbounded memory growth after 30-minute browsing; storage budget configurable (default media 500MB); no forced inference in low power mode. Measure with Instruments, XCTest metrics and physical devices; record OS, device, sample count and thermal conditions. Use lazy lists, thumbnail sizing, cancellation, bounded caches and pagination. Accessibility acceptance includes VoiceOver navigation, largest supported Dynamic Type and keyboard navigation on iPad.

## 14. Testing and release engineering

Unit: parsing, normalization, cursor state, ordering, edition immutability, filters, dedupe, URL safety, HTML sanitization, error mapping and migration. Contract: fixture-based API responses, 401/403/429/5xx, malformed payloads, expired auth, redirects, partial pages. Integration: transactional fetch, concurrent refresh, offline recovery, deletion, account isolation, OPML round trip. UI: onboarding, source management, save/search, finish edition, filtered review, accessibility and errors. Web: actual device login and session lifecycle, manual platform policy checklist. AI: regression corpus and latency/energy tests. Never run real-account destructive tests automatically.

CI on macOS runner: resolve locked dependencies, format/lint, build, unit and integration tests, simulator UI smoke, dependency audit, archive. Use protected branches, PR reviews and signed release tags. TestFlight builds from release candidates; signing credentials in protected CI secrets, not repository. Public releases include changelog, license, privacy notes and known issues. No hidden remotely activated features.

## 15. Delivery plan and acceptance gates

| Phase | Deliverable | Exit gate |
|---|---|---|
| 0 | Policy/technical spikes | Device WebView login tested or fallback selected; API/auth and license review; model availability proven |
| 1 | Native foundation | RSS/Atom, persistence, offline reader, OPML, deterministic finite editions, tests |
| 2 | Open social | Bluesky/Mastodon auth and timeline, source health, provenance, content warnings |
| 3 | Local intelligence | Reversible filters, fallback, evaluation report, performance baseline |
| 4 | Web spaces | Only approved integrations; isolated sessions, honest labels, external fallback |
| 5 | TestFlight | Accessibility, security, migration, crash/performance checks, review notes |
| 6 | v1 | Public source, App Store submission, documentation, support and issue triage |
| 7 | Expansion | iPad/macOS polish, optional sync and additional adapters |

MVP release requires phases 1–3 and phase 5 quality gates. Phase 4 is independent and must not block launch. Estimates only: 6–10 weeks for a focused experienced developer with agent assistance, contingent on authentication, policy and quality; no committed date. Native open feeds should require no mandatory hosting; Apple membership, optional services and paid APIs are separate costs. Prefer donations/sponsorship over subscriptions; do not monetize core attention controls. Any future paid hosted sync must be optional and comply with store rules.

## 16. Agent implementation contract (seed AGENTS.md)

You are building Gwydion, a local-first native information client. Read this specification and relevant ADRs before editing. Work from testable issues; inspect existing code; make small reviewable changes. Never invent API contracts, bypass provider restrictions, add undocumented network calls, log secrets, or substitute mock screens for functioning features. Verify current official docs for any integration. Keep domain logic independent of UI; use dependency injection, typed errors and structured concurrency. Every feature must handle offline/error/empty states, accessibility and account removal where relevant. Add tests alongside behavior; report exact commands and results, including failures and untested device paths. Update docs/ADRs when decisions change. Do not publish, spend money, register domains or enable paid services without owner approval. Do not claim completion for untested behavior. Do not add a mandatory backend, tracking or remote AI without an approved architecture decision.

First implementation issues: initialize repository/license and Xcode targets; define domain types and fixture adapters; implement SQLite migrations; implement RSS/Atom conditional fetch; build source management and reader; implement immutable editions; add tests and CI; spike open-social auth; add local filtering; evaluate web-space permission and device feasibility. Parallel agents may work on isolated modules using agreed interfaces; integrate through reviewed PRs and contract tests.

Definition of done: code builds, relevant tests pass, actual device checks recorded where necessary, UI states and accessibility reviewed, docs updated, privacy/security impact documented, no unresolved high-severity issues. A failing external integration must be marked unavailable rather than faked.

## 17. Open decisions and risks

- Name uniqueness: preliminary search only; no trademark/domain/App Store clearance.
- X/Instagram: authenticated embedded browsing may fail or be restricted; no unified native feed promised. Test on-device and obtain policy clarity.
- Apple review: native utility helps but approval cannot be predicted.
- Local model quality, supported languages and energy use are unknown until benchmarked.
- License choice, minimum OS, palette and donation model are proposals requiring owner confirmation.
- Sync conflict resolution, encryption and retention need separate ADR before implementation. Prefer per-record stable IDs, tombstones and explicit conflict rules for user notes; do not sync provider payloads unless permitted.
- No design mockups, source code, domain registrations or actual integration tests are delivered by this specification.

## 18. Reference and verification register

Apple App Review Guidelines (checked during drafting): https://developer.apple.com/app-store/review/guidelines/ — sections 2.5.6 and 4.2 in particular.
Apple web-view design guidance (checked): https://developer.apple.com/design/human-interface-guidelines/web-views
Mastodon timeline documentation (checked): https://docs.joinmastodon.org/methods/timelines/ and https://github.com/mastodon/documentation/blob/main/content/en/methods/timelines.md
Bluesky embed documentation (checked): https://bsky.network/docs/oembed/
Additional implementation references to verify before coding: https://developer.apple.com/documentation/webkit/wkwebview ; https://developer.apple.com/documentation/foundationmodels ; https://developer.apple.com/documentation/backgroundtasks ; https://docs.bsky.app/docs/api/app-bsky-feed-get-timeline ; https://atproto.com/specs/oauth ; https://developer.x.com/ ; https://publish.twitter.com/ ; https://developers.facebook.com/docs/instagram-platform/ ; https://github.com/groue/GRDB.swift ; https://github.com/nmdias/FeedKit ; https://jsonfeed.org/version/1.1/ . These links are starting points, not proof of permission or compatibility.
