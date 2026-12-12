# Gwydion threat model

**Status: Draft — owner sign-off required.** AGENTS.md lists the threat model as `TBD` until the owner (sole approver
for security sign-off) reviews it. Nothing here is a claim that the app is secure; it records what was checked, how,
and what remains open.

- Drafted: 2026-12-12, issue #52, from [`GWYDION.md`](../../GWYDION.md) §12 and ADRs
  [0001](../adr/0001-phase1-module-architecture-and-storage.md) to [0006](../adr/0006-web-spaces.md).
- Scope: the iOS/iPadOS app and its Swift packages at this commit. The static website (`site/`) and the release
  pipeline are covered only where the app depends on them.
- Review again when a change adds a data flow: accounts, sync, telemetry, local intelligence, a share extension or a
  new connector.

## 1. Assets

| Asset | Where it lives | Why it matters |
|---|---|---|
| Account credentials: Mastodon access tokens and app registrations, Bluesky OAuth tokens and DPoP private keys | Keychain, service `app.gwydion.credentials` (`KeychainCredentialStore.swift`) | Act as the user on their social accounts |
| Web-space sessions: cookies and site data for signed-in websites | One persistent `WKWebsiteDataStore` per space (`WebSpaceLibrary.swift`) | Full session takeover of the user's closed-platform accounts |
| Reading data: subscriptions, items, read/saved state, notes, filter rules, search index | SQLite + FTS5 in Application Support (`SQLiteDatabase.swift`) | Reveals interests and habits; personal data |
| Cached media | Image cache directory (`ImageCaches.swift`) | Same as reading data |
| The device's network position | Implicit | Reaching the user's LAN, router, cloud metadata or localhost services (SSRF) |
| Device resources | Implicit | A hostile input must not hang, crash or exhaust the app |
| Exports (OPML, bookmarks JSON/Markdown) | Files the user shares | Must not carry secrets |

## 2. Actors

- **Feed publisher or any server the app contacts.** It fully controls feed XML/JSON, HTML bodies, image and media
  responses, HLS playlists, redirects, response headers, DNS for its own names and timing. This is the main
  attacker: anyone can publish a feed, and a compromised legitimate site becomes one.
- **Social server.** A Mastodon-compatible server, or a Bluesky PDS, AppView or resolver, controls the JSON the
  connectors decode, including links, media URLs and DIDs.
- **A website inside a web space.** It runs arbitrary JavaScript in its own isolated web view. It tries to navigate
  elsewhere, open popups, start downloads, reach the local network, or pose as another site.
- **Someone who sends the user a file or link** (an OPML file, a feed URL, a handle). The input is crafted.
- **A local attacker with the unlocked device or a device backup.**
- **A supply-chain attacker.** The Swift package has no third-party dependencies (`Package.swift`), so this means
  the toolchain and the CI actions.

## 3. Trust boundaries and entry points

1. **Network → parsers.** Every byte from the network is untrusted:
   - `SyndicationParser` (RSS, Atom, JSON Feed);
   - `OPMLCodec`;
   - `FeedDiscovery` (HTML `<link>`);
   - `HTMLSanitizer`;
   - `MastodonMapper` and `BlueskyMapper` (Decodable);
   - `HLSPlaylist`;
   - the image decoder (ImageIO).
2. **App → network.** Every outgoing request goes through `URLSessionHTTPClient`, except AVPlayer's own media
   fetches (after `MediaPreflight`) and WebKit's loads in web spaces.
3. **User input → recognisers.** `ProviderRecognizer`, `WebSpaceAddress.validate`, and OPML import from Files.
4. **OAuth callbacks** on the custom scheme `app.gwydion:` (`OAuthSupport.authorizationCode`).
5. **Web-space web views → app.** Only navigation decisions, UI delegate calls (dialogs, file picks, popups) and KVO
   of address, title and progress cross this boundary. There are no scripts, message handlers or cookie reads.
6. **App → disk:** SQLite, the Keychain, caches and exports.

## 4. Threats and controls

Each row names a control in place and where it lives. "Fuzzed" means it is covered by the deterministic fuzz suites
added in issue #52, which run in `swift test`.

### 4.1 Malicious feed content (GWYDION.md §12 "malicious feeds/HTML")

| Threat | Control | Evidence |
|---|---|---|
| Script, style or handler content reaching the reader | `HTMLSanitizer` removes dangerous elements with their content (and unclosed raw-text elements to the end of the document), strips every tag, and decodes entities in one pass so it cannot double-decode. The reader renders plain text only; no web view, no scripts (ADR-0001). | `HTMLSanitizerTests`; fuzzed: `HTMLSanitizerFuzzTests` |
| Algorithmic complexity (ReDoS) stalling refresh | Every sanitizer and discovery pattern searches only up to its terminator's last occurrence. Dangerous-block removal is a linear loop. Attribute names match possessively. Before issue #52, 20 000 repeated `<img ` took 32 s. | `HTMLSanitizerFuzzTests` (pathological sizes), `FeedDiscoveryFuzzTests` |
| XXE and entity expansion ("billion laughs") | `shouldResolveExternalEntities = false`. A `<!ENTITY` byte check in UTF-8, UTF-16 LE/BE and UTF-32 LE/BE runs before parsing, and the parser delegates abort on every entity declaration the parser reports (`XMLSafety.swift`; the UTF-16 gap was closed in #52; the parser does not report an external entity in a UTF-16 document, which the byte check covers). The byte check also rejects a feed that merely mentions `<!ENTITY` inside CDATA or a comment (a rare false positive, kept for safety). `scripts/check_architecture.py` forbids enabling external entities. | Fuzzed: UTF-8, UTF-16LE/BE and parameter-entity billion-laughs (`ConnectorsFuzzTests`) |
| Crashes from malformed input | Decodable models with lenient fields. The OPML importer no longer traps on case-variant duplicate attributes (#52). JSON nesting is bounded by `JSONDecoder`, XML depth by libxml2. | Fuzzed: mutated, truncated and random-byte inputs for every parser |
| Oversized responses | `HTTPRequest.maxResponseBytes`: 5 MB by default, 10 MB for images, 2 MB for playlists, enforced while streaming (`HTTPClient.swift`). Feeds are capped at 200 items per parse. | `HTTPClientTests`, `ConnectorsFuzzTests` |
| Unsafe links or media from feeds | Item links must be `http(s)` with a host (`URLValidator.validateExternalLinkURL`). Images must be `https` and pass `ImageReferencePolicy`. Video and audio must be `https` on a public host (`MediaReferencePolicy.playableURL`); anything else becomes a plain link. | Fuzzed invariants in `ConnectorsFuzzTests` (`checkSafe`) |
| Prompt injection into local intelligence | Not applicable yet: no local model ships. Filters only compare user-entered values with feed text (`SmartFilter`). | `EditionBuilderTests` "treated as data only" |

### 4.2 SSRF and local-network access (GWYDION.md §12 "SSRF-like local resource access")

| Threat | Control | Evidence |
|---|---|---|
| Literal private addresses in any notation | `URLValidator.isLocalOrPrivateHost`: `inet_aton` forms (decimal, octal, hex, 1–4 parts), IPv6 including IPv4-mapped, compatible and NAT64 forms, zone IDs, trailing dots, and local names (`localhost`, `.local`, `.internal`, `.home.arpa`). Foundation's IDNA mapping turns full-width digits and literal ideographic dots into ASCII; percent-encoded ideographic or full-width dots are mapped to "." by `DomainMatching.mappingDotVariants` before host checks (review of PR #55). The DNS check below remains the backstop for any notation the literal check misses. | `URLSafetyTests`; fuzzed: `URLSafetyFuzzTests` |
| Public names resolving to private addresses (DNS rebinding) | `AddressGuard` resolves every host and every redirect hop, and refuses if any address is private (`HostResolution.swift`). | `RedirectAndDNSTests` |
| Redirects to private targets; credential leakage on redirect | Redirects are followed manually and every hop is revalidated (`RedirectPlanner`). `Authorization`, `DPoP`, `Cookie` and `Proxy-Authorization` are dropped across origins. At most 5 hops. | `RedirectAndDNSTests`, `HTTPClientTests` |
| Plain HTTP | ATS with no blanket exceptions (architecture check). `https` only unless the user opts in. | `scripts/check_architecture.py` |
| Media streams (AVPlayer resolves and redirects on its own) | `MediaPreflight` resolves, follows redirects through the strict client, and checks every URI of an HLS playlist (one nesting level). The player gets no cookies. | `MediaPreflightTests`; fuzzed: `MediaPreflightFuzzTests` |
| Web spaces reaching local addresses | The navigation policy blocks local literals and names for pages, frames and popups (`WebSpaceNavigationPolicy`). | `WebSpaceNavigationPolicyTests`; fuzzed: `WebSpaceNavigationFuzzTests` |

### 4.3 Tracking and privacy (GWYDION.md §12 "tracking pixels")

- Tracking pixels and beacons are dropped: images of 3 px or less, known tracking hosts and beacon file names
  (`ImagePolicy.swift`). The "Load images" switch keeps every image host uncontacted (`AppModel`, `.cacheOnly`).
- Ephemeral `URLSession` with no cookies and no URL cache for feeds (`HTTPClient.swift`).
- One fixed User-Agent (`GwydionUserAgent`), with no device or account identifiers.
- Provider switches: YouTube and robots.txt opt-in services are refused before the first request and at every
  redirect while off (`ProviderAvailability.refusal`, `SourcePlatform.identify`). Since #52, a trailing root dot
  (`music.youtube.com.`) no longer gets past them (`DomainMatching`).
- No analytics, advertising or crash-reporting SDK. No telemetry. No server of Gwydion's own except the static
  Bluesky client-metadata document.

### 4.4 Token theft and cross-account leakage (GWYDION.md §12)

- Credentials are stored in the Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so they are
  excluded from backups and device migration (`KeychainCredentialStore.swift`, ADR-0002).
- The database file is protected with `completeUntilFirstUserAuthentication` (`SQLiteDatabase.swift`), and the
  image cache likewise and excluded from backup (`ImageCaches.swift`).
- OAuth:
  - PKCE and a `state` check on every callback (`OAuthSupport`);
  - Bluesky PAR, DPoP-bound tokens and verification of `sub` against the resolved DID (`Bluesky.swift`,
    `DPoP.swift`);
  - Mastodon `force_login`.
- Account removal deletes the Keychain items and cascades to sources, items, attachments, cursors, item states,
  search rows and edition entries (`AccountService.removeAccount`, `GwydionStore.removeAccount`).
- No secret logging: production code has no `print`, `Logger` or `os_log` calls.
- Exports contain no tokens (`BookmarkExporter`, `OPMLCodec.export`).

### 4.5 Web-session phishing and isolation (GWYDION.md §12 "web-session phishing", ADR-0006)

- **Off by default:** web spaces stay behind Settings → Experimental, and App Store shipping is blocked until the
  device checklist passes.
- **One persistent store per space:** never shared with Safari or with another space. "Sign out and clear data"
  replaces the store; removing a space deletes its store, with retries saved for failures (`WebSpaceLibrary`).
- **No injection, bridges or data reads:** no scripts, content rules, message handlers, cookie or website-data
  reads, snapshots, custom user agent or downloads. `scripts/check_architecture.py` enforces this heuristically.
- **HTTPS only:** top-level pages stay on the space's hosts and everything else asks first. A popup's origin bar
  always shows the real host, never shows a blank popup as secure, and names the opener (`WebSpacePopupOrigin`).
- **Blank windows:** a blank window may be opened only by the page or by a frame from one of the space's hosts.

### 4.6 Supply chain and release

- No third-party Swift dependencies. Adding one requires a documented reason, a pinned lockfile entry and a
  license check (AGENTS.md).
- `eng security` runs gitleaks, semgrep and actionlint. osv-scanner is skipped because there is no lockfile.
  CI (`agent-verify.yml`) runs the architecture check and the scanners.
- Release builds are signed locally on the owner's Mac. Keys live in the macOS Keychain, never in the repository
  or CI (`docs/release.md`).

### 4.7 Deletion failures (GWYDION.md §12)

- Account removal is one SQLite transaction. Sources cascade to items, attachments, cursors, item states and edition
  entries, and a trigger removes the FTS rows (`GwydionStore.removeAccount`). Bookmarks the user saved survive, with
  their item link cleared, because they are the user's own data.
- Web-space store deletion waits for teardown, and failed deletions are persisted and retried at launch
  (`WebSpaceLibrary`).
- The image cache has an explicit purge (`ImagePipeline`).

## 5. Residual risks

1. **DNS rebinding race (ADR-0001).** URLSession and AVPlayer resolve again when they connect, so a hostile DNS
   server with a very short TTL can race `AddressGuard`. Closing this needs connection-level address pinning
   (for example Network.framework with a resolved endpoint).
2. **Player refetch (ADR-0005).** After the preflight, the player fetches again. A server can answer differently,
   and a live playlist can change; only one nesting level is checked.
3. **Web-space subresources (ADR-0006).** `fetch`, XHR, WebSocket and image requests from a website never reach
   the navigation delegate, and neither does a public name resolving privately. iOS's Local Network permission is
   the backstop.
4. **The websites' own tracking inside web spaces.** Disclosed to the user, not prevented.
5. **Backups.** iCloud or device backups of the app container may include the database and web-space stores.
   Credentials are excluded.
6. **ICU limits in the sanitizer.** A single tag with somewhere between 50 000 and 200 000 characters of attribute text
   exceeds ICU's match-stack limit (measured: 50 000 parses, 200 000 does not). Its attributes are then ignored and the image is dropped. This is safe (nothing is
   shown), but it is a silent loss of that image.
7. **Image decoding** relies on ImageIO. The pipeline caps bytes, refuses SVG and downsamples, but
   decoder-level vulnerabilities are Apple's to fix.
8. **Heuristic web-space API check.** The architecture script searches source text. Code review remains the real
   gate.
9. **Sign-in flows on devices** for Mastodon, GoToSocial, Pixelfed, Akkoma, Pleroma and Bluesky are not
   automatically verifiable (ADR-0002, ADR-0004).

## 6. Device-verification items (not verifiable in `swift test` or the simulator)

These items are **unverified** until run by hand and recorded:

- [ ] ADR-0006 physical-device checklist for web spaces, complete, on an iPhone and an iPad. It covers:
  - password and 2FA sign-in;
  - OAuth popups;
  - persistence;
  - per-space isolation;
  - sign out and clear;
  - removal;
  - leave prompts;
  - refused downloads;
  - app links after a tap;
  - media and Picture in Picture;
  - uploads;
  - accessibility;
  - account switching;
  - logout.
- [ ] iOS Local Network permission prompt appears before any web space or feed reaches a LAN address.
- [ ] Mastodon sign-in, refresh and account removal on a device. The Keychain items are gone afterwards (ADR-0002).
- [ ] Bluesky sign-in (PAR, DPoP, callback) on a device, then removal.
- [ ] Keychain accessibility class and the database file protection class observed on a locked device.
- [ ] Media preflight then playback on a device, including Low Data Mode holding media until tapped.

## 7. Sign-off

| Role | Name | Date | Decision |
|---|---|---|---|
| Owner (security sign-off, AGENTS.md) | | | Pending |
