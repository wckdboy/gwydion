# ADR-0001: Phase 1 Modular SwiftPM Architecture and Zero-Dependency Storage/Parsing

- **Status / date / owner:** Accepted (Phase 1 implementation) · 2026-12-11 · Owner `TBD` (confirm in `AGENTS.md`)

## Context and constraints

Gwydion is a local-first, chronological, finite-edition native Apple application specified in [`GWYDION.md`](../../GWYDION.md) and governed by [`AGENTS.md`](../../AGENTS.md). Phase 1 delivers the native foundation: RSS 2.0 / Atom 1.0 / JSON Feed 1.1 ingestion, OPML import/export, transactional SQLite persistence with offline full-text search, deterministic immutable finite editions, an accessible offline reader, and tests.

Key constraints from `AGENTS.md` and `GWYDION.md`:
- Domain and data packages must never import `SwiftUI` or `WebKit`.
- Swift 6 strict concurrency (`Sendable`, actor isolation for storage and fetch coordination, no main-actor blocking).
- Transactional, forward-versioned SQLite migrations; fetch cursors committed only after item transactions commit; cascading deletion to FTS indexes and local caches.
- XXE-safe XML parsing (`shouldResolveExternalEntities = false`), SSRF/scheme-validated URL fetching with redirect revalidation, and sanitized offline reader HTML.
- Project license is still `TBD` (proposed `MPL-2.0`), so adding third-party dependencies before license confirmation introduces avoidable supply-chain and licensing overhead.
- Builds and tests must run deterministically offline on macOS (`swift test`) and iOS/iPadOS simulators (`./.agents/bin/eng apple test`).

## Decision

1. **Umbrella SwiftPM manifest with `Packages/` directory boundaries:**
   Define one root [`Package.swift`](../../Package.swift) using Swift 6 language mode (`swiftLanguageModes: [.v6]`) with explicit targets mapped to the planned layout in `GWYDION.md` §6:
   - `GwydionCore` (`Packages/GwydionCore/`) — Pure domain models, URL safety, HTML sanitizer, deterministic hashing, WCAG palette math, repository/connector protocols. Dependencies: `Foundation` only.
   - `GwydionStorage` (`Packages/GwydionStorage/`) — Actor-isolated SQLite3 + FTS5 database, forward-versioned transactional migrations, repository implementations, JSON/Markdown bookmark exporters. Dependencies: `GwydionCore`, system `SQLite3`.
   - `GwydionNetworking` (`Packages/GwydionNetworking/`) — SSRF-safe `URLSession` HTTP client with redirect revalidation, conditional GET (`ETag` / `Last-Modified`), bounded response reading, `Retry-After` parsing, typed error mapping. Dependencies: `GwydionCore`.
   - `GwydionConnectors` (`Packages/GwydionConnectors/`) — `FeedConnector` implementations for RSS 2.0, Atom 1.0, JSON Feed 1.1, HTML `<link rel="alternate">` discovery, OPML 2.0 import/export, the actor-isolated `FeedRefreshCoordinator` (bounded concurrency, per-source failure isolation, `Retry-After`), and synthetic demo fixtures. Dependencies: `GwydionCore`, `GwydionNetworking`.
   - `GwydionEditions` (`Packages/GwydionEditions/`) — Deterministic finite edition snapshot builder, immutability reconciliation (deletions/revocations only), read/skip/undo/completion engine. Dependencies: `GwydionCore`.
   - `GwydionDesignSystem` (`Packages/GwydionDesignSystem/`) — Editorial instrument color tokens, 4pt layout tokens, accessible reader typography, shared SwiftUI chrome. Dependencies: `SwiftUI` and `GwydionCore` (only for the palette hex values, so contrast is unit-tested without UI frameworks); never storage, networking, connectors or editions.
   - `GwydionFeatures` (`Packages/GwydionFeatures/`) — Adaptive iPhone/iPad SwiftUI views and `@MainActor` view models for Today, Reader, Sources, Saved, and Search. Dependencies: `GwydionCore`, `GwydionStorage`, `GwydionNetworking`, `GwydionConnectors`, `GwydionEditions`, `GwydionDesignSystem`, `SwiftUI`.
   - `GwydionWebSpaces` (`Packages/GwydionWebSpaces/`, added by [ADR-0006](0006-web-spaces.md)) — Experimental isolated web spaces. A UI-layer package and the only one allowed to import `WebKit`. Dependencies: `GwydionCore`, `GwydionDesignSystem`, `SwiftUI`, `WebKit`; never storage, networking, connectors, editions or features. `GwydionFeatures` depends on it.
   - `Apps/Gwydion/` + `project.yml` (XcodeGen) — Thin iOS/iPadOS app entrypoint and privacy manifest (`PrivacyInfo.xcprivacy`). `Gwydion.xcodeproj` is generated from `project.yml` and git-ignored, so the spec is the single source of truth. The composition root is `AppModel.live()` in `GwydionFeatures`.

2. **Zero external dependencies in Phase 1:**
   Use Apple's built-in `SQLite3` (with WAL mode, `PRAGMA foreign_keys = ON`, and FTS5), `Foundation.XMLParser` (explicitly enforcing `shouldResolveExternalEntities = false`), and `Foundation.JSONDecoder` behind repository and connector protocols.

3. **Executable fitness check:**
   Enforce module import boundaries and security invariants via [`scripts/check_architecture.py`](../../scripts/check_architecture.py), wired into `.agents/engineering.json` (`fast` and `full` profiles).

4. **Transactions hold actor isolation end to end:**
   `SQLiteDatabase.transaction { db in ... }` runs a synchronous body with the database passed as an `isolated` parameter between `BEGIN IMMEDIATE` and `COMMIT`. Because the body has no suspension points, no other caller can interleave statements inside a transaction (actor reentrancy only occurs at `await`). Separate `beginImmediate()`/`commit()` calls across `await`s are not offered.

## Alternatives and tradeoffs

1. **Adopt `GRDB.swift` and `FeedKit` immediately (rejected for Phase 1):**
   - *Pros:* Mature query builder and pre-built RSS/Atom/JSON Feed parser.
   - *Cons:* Introduces third-party dependencies before license confirmation, requires lockfile/network resolution in clean environments, and still requires custom wrapping for JSON Feed edge cases, XXE guarantees, and Swift 6 `Sendable` strictness.
   - *Reversibility:* Because persistence and connectors live behind `GwydionCore` protocols, adopting `GRDB.swift` or a third-party parser in a later phase is an internal swap within `GwydionStorage` or `GwydionConnectors` via a follow-up ADR.

2. **Separate `Package.swift` per subdirectory in `Packages/` (rejected for Phase 1):**
   - *Pros:* Independent semantic versioning per package.
   - *Cons:* Adds 7 manifests and repeated XcodeGen package references for a single-repo app with no external package consumers, slowing down builds and `swift test`.
   - *Reversibility:* Straightforward to split later if any module is published standalone.

3. **Single monolithic app target with folders (rejected):**
   - *Pros:* Minimal setup.
   - *Cons:* Fails to enforce domain/UI isolation at compile time and cannot run headless domain/storage/connector tests rapidly with `swift test`.

## Consequences and risks

- **Positive:** Compile-time dependency direction enforcement; fast `swift test` feedback loop on macOS plus iOS Simulator verification via `eng apple test`; zero external licensing or supply-chain risk during Phase 1; strict Swift 6 concurrency from commit one.
- **Risks:** Hand-maintained SQLite3 bindings and XML/HTML parsing require thorough unit and fuzz-like malformed-fixture tests to avoid pointer/lifetime bugs or missed RSS/Atom edge cases. Mitigated by strict `defer { sqlite3_finalize(stmt) }` helpers, parameterized bindings only (zero SQL interpolation of user values), and extensive malformed-input tests in `Tests/`.

- **Known residual risks (Phase 1):**
  - SSRF (updated for issue #3): literal private, loopback and link-local addresses are blocked in every
    notation `inet_aton`/`inet_pton` accept. Every host, including every redirect hop, is also resolved
    (`AddressGuard`), and the request is refused if *any* resolved address is private. Redirects are
    followed manually (`RedirectPlanner`), and `Authorization`, `DPoP`, `Cookie` and `Proxy-Authorization`
    headers are dropped when a redirect changes origin. Remaining risk: URLSession resolves the name
    again when it connects, so a hostile DNS server with a very short TTL could still race the check
    (DNS rebinding). Closing that would need connection-level address pinning, for example
    `Network.framework` with a resolved endpoint, which is a larger change.
  - The reader renders sanitized plain text (paragraph structure only). Links, emphasis and images inside article bodies are dropped rather than rendered.
  - UI strings are written as SwiftUI localizable literals but no `Localizable.xcstrings` (English/Danish) exists yet.

## Verification / rollback

- **Verification:**
  1. `python3 scripts/check_architecture.py` (observed failing on a planted `import SwiftUI` inside `Packages/GwydionCore/`, then passing on clean code).
  2. `swift test` passing all unit, contract, and integration suites with Swift 6 strict concurrency.
  3. `./.agents/bin/eng apple test --platform ios|ipados --project Gwydion.xcodeproj --scheme Gwydion` passing the XCUITest smoke test on iPhone and iPad simulators.
  4. `./.agents/bin/eng verify --profile full` returning `PASS` with fresh verified evidence.
- **Rollback:** Revert the commit introducing `Package.swift`, `Packages/`, `Apps/`, `project.yml`, and `scripts/check_architecture.py`; no shipped database migrations or external users exist yet.

## References and supersedes

- [`GWYDION.md`](../../GWYDION.md) §§1, 4–8, 11–16
- [`AGENTS.md`](../../AGENTS.md)
- Supersedes: none
