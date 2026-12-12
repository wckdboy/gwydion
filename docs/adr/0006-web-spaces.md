# ADR-0006: Web spaces (experimental)

- **Status / date / owner:** Proposed (issue #43) · 2026-12-12 · Owner: `wckdboy/gwydion` repository owner. Ships
  behind Settings → Experimental → Web spaces, off by default, until verified on physical devices and
  policy-reviewed (AGENTS.md: "Web-space isolation").
- **Charter gate and release blocker:**
  - The owner explicitly asked for this feature on 2026-12-12 ("way more social media platforms by embedding a web
    browser / store a cookie / sign-in").
  - AGENTS.md keeps experimental web spaces disabled until they are verified on physical devices and
    policy-reviewed. The Settings switch is that gate: it is off by default and nothing loads until the user turns
    it on.
  - The switch ships in internal TestFlight builds, so the owner can work through the physical-device checklist
    below on real devices.
  - Before any App Store submission, every item of that checklist must pass and this ADR must be Accepted. Until
    then this is a release blocker (`docs/release.md`).

## Context and constraints

On 2026-12-12 the owner asked for "way more social media platforms by embedding a web browser / store a cookie /
sign-in". Closed platforms (X, Instagram, Threads, Facebook, TikTok, LinkedIn and others) offer no feed Gwydion may
ingest (ADR-0004). GWYDION.md §9 already defines the only acceptable form: the platform's own website, in an
isolated browser surface, with the provider's own sign-in.

Binding constraints:

- **AGENTS.md, "Web-space isolation":**
  - top-level HTTPS navigation only, in isolated `WKWebView` surfaces;
  - authentic provider login;
  - never mixed into native feed cards and never scraped;
  - no script injection into login, payment or account-security pages;
  - disabled until verified on physical devices.
- **GWYDION.md §9:**
  - origin visibility, back/forward, reload, open externally and clear-session controls;
  - persistent, isolated website data stores where the OS allows;
  - no cookie copying or token export;
  - no JavaScript bridge by default;
  - a session timer independent of page content;
  - App Store review disclosure.
- **ADR-0001:** domain packages never import WebKit or SwiftUI.

## Decision

1. **Module.** A new UI-layer package, `GwydionWebSpaces`:
   - Depends on `GwydionCore` (`URLValidator`) and `GwydionDesignSystem`.
   - Imports SwiftUI, WebKit and Network.
   - It is the only package allowed to import WebKit. `scripts/check_architecture.py` forbids WebKit in
     `GwydionFeatures` and every domain package, and forbids this package from importing storage, networking,
     connectors, editions or features.
   - `GwydionFeatures` embeds its `WebSpacesView` and owns the `WebSpaceLibrary` in `AppModel`.

2. **Model** (`WebSpace`, GWYDION.md §7):
   - id and title;
   - an HTTPS start URL;
   - allowed hosts;
   - a data-store identifier (UUID);
   - optional catalog id.

   The user's spaces are saved as `gwydion-web-spaces/v1` JSON in the app's `UserDefaults`. The saved data holds no
   cookies, tokens or page content.

3. **Isolation and persistence:**
   - Each space uses its own persistent `WKWebsiteDataStore(forIdentifier:)` (iOS 17+). Sign-in survives relaunches,
     and is separate from every other space and from Safari.
   - Adding the same platform twice gives two separate spaces, for example for two accounts.
   - Gwydion only ever creates or deletes a whole store. It never reads, copies, exports or restores cookies or
     website data.

4. **Store lifecycle** (`WebSpaceLibrary`, behind the `WebsiteDataStoreManaging` protocol so it is unit-tested):
   - **"Sign out and clear data":** closes the space and gives it a new store identifier at once. The old store is
     deleted with `WKWebsiteDataStore.remove(forIdentifier:)` once every web view using it (main view and popups) has
     been torn down. WebKit requires that.
   - **Removing a space:** deletes its store the same way.
   - **Pending removals:** a store waiting to be deleted is saved in `pendingStoreRemovals` before the deletion
     starts. It is retried when its last web view closes and on the next launch, so a failure or crash never leaves a
     signed-in store behind unnoticed.
   - **"Remove All Spaces"** (Settings → Experimental): deletes every space's store and any other store the app has
     created (`WKWebsiteDataStore.allDataStoreIdentifiers`). No other feature uses identified stores. It is shown
     whenever a space exists or any store is on the device, so a signed-in store is never left with no way to
     delete it, for example after the saved spaces could not be read.
   - **Launch cleanup** (`cleanUpAtLaunch`, even while the switch is off): every store that no space owns is queued
     for deletion, pending deletions are retried, and a pending deletion of a store that no longer exists is dropped.
     WebKit is not asked at all when no space state was ever saved, so people who never use web spaces do not load
     it at launch.
   - **Turning the switch off** hides the tab and keeps spaces and their data.

5. **Navigation policy** (`WebSpaceNavigationPolicy`, pure and unit-tested):
   - **Main frame:**
     - HTTPS pages on the space's hosts, or a subdomain of one, load in place. The hosts are the platform's own
       domains plus the sign-in and CDN domains it navigates through.
     - The shared sign-in providers (`accounts.google.com`, `appleid.apple.com`) also load in place.
     - Any other HTTPS site asks: "Open in Browser", "Allow <site> in This Space" (saved on that space) or
       "Cancel".
     - Plain `http` asks to open in the browser.
     - Local addresses are refused (`BlockReason.localAddress`, `URLValidator.isLocalOrPrivateHost`). This checks
       the address text only: private, loopback and link-local IP literals and local names such as `localhost` and
       `*.local`. See "Local network" under Consequences for what it does not cover.
   - **Subframes:**
     - HTTPS frames (players, captchas, sign-in widgets) and page-generated `blob:`/`data:` frames are allowed.
     - `http` frames and local hosts are refused.
   - **New windows** (`target=_blank`, `window.open`):
     - In-space and sign-in addresses open as an in-space popup sheet. The popup uses the configuration WebKit
       passes in (same store), so OAuth popups can report back to their opener.
     - A blank window (no address, or `about:blank`) shows only what its opener writes into it. It opens only when
       the page itself (the main frame) asks, or an embedded frame whose security origin is one of the space's
       hosts or a sign-in host. A third-party frame (an ad or embed) cannot open one (`BlockReason.untrustedOpener`).
     - Other addresses ask.
     - WebKit's own popup blocker stays on (`javaScriptCanOpenWindowsAutomatically = false`).
     - Only one popup is open at a time.
   - **Never pages:** `data:`, `blob:`, `file:` and `javascript:` main-frame or window navigations, and
     `about:` pages other than `about:blank`/`about:srcdoc`.
   - **Other apps:** `mailto:`, `tel:` and app links ask only after a tap. Script and hidden-frame attempts to open
     an app are refused silently.
   - **Downloads** (download attribute, attachment or unshowable responses) are refused. A main-frame download offers
     to open in the browser. Nothing is saved.

6. **Browser surface** (`WebSpaceBrowser`, full screen with system Liquid Glass toolbars):
   - **Origin bar:** the page's real host (never its title) with a lock, or a warning when content is not all
     secure. Popups show their own origin bar, always with "Opened by <opener's host>". A popup with no web address
     of its own (nil or `about:`) shows "No web address" with the warning, never a lock (`WebSpacePopupOrigin`).
   - **Long-press link previews are off** (`allowsLinkPreview = false`): a preview would load the link outside this
     navigation policy.
   - **Controls:** back, forward, reload/stop, Share Link, Open in Browser, About This Space, Sign Out and Clear Data.
   - **Progress and errors:** a progress bar, and an error state with Try Again and Open in Browser. Cancelled loads
     (`NSURLErrorCancelled`) and loads the space refused on purpose (`WebKitErrorDomain` 100–102, and 204 for media
     handed to the player) show no error (`WebSpaceLoadErrorFilter`).
   - **Media and Low Data Mode:** inline media and Picture in Picture are allowed. Sound always waits for a tap. In
     Low Data Mode (read with `NWPathMonitor` before the view is created), all media waits for a tap. WebKit has no
     public Low Data Mode switch.
   - **Configuration:** WebKit's default user agent (no spoofing), fraudulent-website warnings on,
     `upgradeKnownHostsToHTTPS`, no data detectors, not inspectable.
   - **Page `alert()`/`confirm()`** are shown natively, titled "<host> says" ("This page says" when the frame has no
     host). `prompt()` is declined. One dialog, one file picker and one leave question at a time
     (`WebSpaceQuestions`):
     - a new dialog or file picker first answers the waiting one with its default (cancel, `false`, no files);
     - a popup's dialog, picker and question are answered when the popup closes, and everything when the space
       closes, so WebKit is never left waiting;
     - while a leave question is showing, new leave requests are ignored, so a page cannot swap its address under the
       user's finger.
   - **Permissions:** camera, microphone and motion are denied. The app declares no capture use.
   - **Uploads:** `<input type=file>` opens a Files picker, over the popup when the popup asked. Picked files are
     copied to a temporary folder, so the system's camera option, which needs an undeclared permission, never
     appears. Each copy gets its own folder, so two files with the same name both upload. The folder
     (`tmp/WebSpaceUploads`, `WebSpaceUploads`) is deleted when a space closes, at launch and by Remove All Spaces.
   - **Accessibility:** the web view carries no accessibility label of its own, which could make the page a single
     element and hide it from VoiceOver. The chrome around it is labelled.
   - **Session note:** "You've been here n min" in the toolbar. It is counted by Gwydion while the space is on screen
     (background time excluded), shown from one minute, never an alert, and can be turned off on the Spaces screen.
   - **Honest label:** shown the first time a space opens, and in About This Space: "This is the X website, signed in
     only inside Gwydion. Gwydion does not read or rank its posts."
   - The Spaces list labels every space "Web" (GWYDION.md §4).

7. **Catalog** (checked 2026-12-12; every start URL is the platform's own HTTPS address):
   - **Suggested:**
     - X (`x.com`)
     - Instagram
     - Threads (`threads.com`)
     - Facebook
     - TikTok
     - LinkedIn
     - Reddit
     - Pinterest
     - YouTube (`m.youtube.com`)
     - Twitch
   - **Not suggested, with the reason shown:**
     - Snapchat: Snapchat for Web supports computer browsers only.
     - Discord: its help center lists mobile browsers as not supported.

     Both can still be added as custom spaces (they may work on iPad, which requests desktop sites).
   - **Custom spaces:** any HTTPS site, validated with `URLValidator.validateFetchURL` (no private hosts, no embedded
     credentials) plus an HTTPS-only check. The site's host, without `www.`/`m.`/`mobile.`, and its subdomains open in
     place.
   - **About This Space** lists the space's hosts and, separately, the shared sign-in hosts (`accounts.google.com`,
     `appleid.apple.com`) that open inside every space.

8. **Explicitly not done:**
   - no user scripts;
   - no injected CSS;
   - no JavaScript bridge or message handlers;
   - no JavaScript evaluation;
   - no content blockers;
   - no cookie-store or website-data access beyond deleting a store;
   - no website-data export or restore (the iOS 26 data-export API is not used);
   - no custom user agent;
   - no snapshots, web archives, PDFs or find-in-page;
   - no app-supplied HTML, file URLs or URL scheme handlers, and no downloads;
   - no scraping, headless loading or DOM reading;
   - no notifications;
   - nothing from a space enters editions, search, filters or the database.

   `scripts/check_architecture.py` fails `eng verify` and CI if any of these WebKit APIs appears in the package, if
   WebKit is imported anywhere else (including `Apps/`), or if WebKit is re-exported (`@_exported import`). The
   check is a heuristic: a text search for known API names, plus key-value coding with a computed key or a key
   naming one of them. It catches accidental use and obvious workarounds, not deliberately obfuscated code; code
   review stays the real gate.

## Alternatives and tradeoffs

1. **SwiftUI `WebView`/`WebPage` (iOS 26).** Rejected for now. It does not expose new-window creation with the
   opener's configuration, which OAuth popups need, or the open-panel hook. Revisit when it does.
2. **`SFSafariViewController`.** Rejected. It shares Safari's cookies (no per-space isolation or multiple accounts),
   and an app cannot clear its data.
3. **`ASWebAuthenticationSession` plus native feeds.** Not possible: these platforms offer no feed Gwydion may read
   (ADR-0004).
4. **Allow every host inside a space.** Rejected. A space would become a general-purpose browser (a non-goal), and the
   origin promise would weaken.
5. **Storing spaces in SQLite (migration v7).** Deferred. Spaces are a short settings-like list with no relation to
   items. `UserDefaults` avoids a schema change while the feature is experimental. A move to SQLite needs a migration
   and a new ADR.

## Consequences and risks

- **Sign-in may fail on some providers inside an embedded web view:**
  - Google refuses OAuth in embedded browsers ("disallowed_useragent"), so "Sign in with Google" inside a space may
    not work. The site's own sign-in and Open in Browser remain.
  - Platforms can also block or degrade `WKWebView` sessions at any time.
  - Gwydion does not work around either (no user-agent spoofing), and must not.
- **Local network (residual risk).** The navigation policy refuses only addresses whose text names the local
  network (IP literals and local names). It does not see:
  - public-looking hostnames that resolve to private addresses (DNS rebinding and similar);
  - `fetch`, XHR, WebSocket, image and other subresource requests, which never reach the navigation delegate.

  A content rule list could block some of these, but this ADR rules content blockers out; changing that is an
  amendment for the owner. The real backstop is iOS's Local Network privacy permission, which asks the user before
  the app, including its web views, reaches devices on the local network. The `ws`/`wss` case in the policy only
  refuses a link or window pointed at a WebSocket address.
- **Tracking:** the websites' own tracking, cookies and ads apply inside a space. Disclosed in the opt-in alert,
  About This Space and the privacy policy.
- **iCloud and device backups** of the app container may include the stores' data, like Safari-equivalent website
  data. Gwydion has no sync of its own.
- **App Store review** must be told about web spaces:
  - what they are, that they are off by default, and that they are experimental;
  - that the app's native functionality (feeds, editions, reader) stands on its own;
  - that there is no scraping or injection.

  Review of each platform's current terms on embedding is the owner's sign-off. Approval is not guaranteed. If review
  fails, ship with web spaces removed or external links only (GWYDION.md §9).
- **WebKit quirk:** `WKWebsiteDataStore`'s class-level functions (`allDataStoreIdentifiers`,
  `remove(forIdentifier:)`) crash inside WebKit (null run loop, SIGSEGV) when no WebKit object has been created in the
  process yet. This hit "Remove All Spaces" before any space had been opened. `WebKitDataStores` creates an empty,
  unused non-persistent store first. Regression test: `WebKitDataStoresTests`.
- **New data flow:** documented in the privacy policy (site/privacy, 12 December 2026).

## Verification / rollback

- **Unit tests** (`swift test --filter GwydionWebSpacesTests`):
  - navigation policy: allowed hosts, look-alike hosts, HTTPS enforcement, local addresses, subframes, popups and
    blank-popup openers, schemes, app links, downloads;
  - load-error filter, popup origin display, page questions (dialogs, file picks, leave prompt), upload copies;
  - catalog: HTTPS, hosts, coverage of requested platforms;
  - custom-address validation reusing `URLValidator`;
  - the live `WebKitDataStores` listing and deleting before any web view exists (the crash above);
  - store lifecycle with fakes: unique stores, sign-out rotation, deletion only after teardown, pending removals
    saved and retried, remove-all including orphans, orphans deleted at launch, Remove All offered for orphans,
    persistence.
- **UI test** (`GwydionWebSpacesUITests`): the gate (off by default, explaining alert), the Spaces tab, adding a
  custom and a catalog space, an `http` address refused, switch off keeps spaces, Remove All Spaces. No space is
  opened, so no network.
- **Physical-device checklist (GWYDION.md §9; all unverified as of this ADR).** On an iPhone and an iPad, for each
  suggested platform:
  - [ ] sign-in with password;
  - [ ] two-factor authentication (SMS, authenticator, passkey or security key);
  - [ ] OAuth/login popups ("Continue with Google/Apple/Facebook") open, complete and return;
  - [ ] sign-in persists across app relaunch and device restart;
  - [ ] two spaces of one platform stay signed in to different accounts, and Safari stays unaffected;
  - [ ] Sign Out and Clear Data signs out (reopen shows the login page), and the old store is gone
    (`allDataStoreIdentifiers`);
  - [ ] Remove space and Remove All Spaces delete stores;
  - [ ] navigation to other sites asks;
  - [ ] downloads are refused;
  - [ ] `mailto:`/app links ask after a tap;
  - [ ] media plays inline, Picture in Picture works, and Low Data Mode holds media until tapped;
  - [ ] uploads via Files work, and no camera option crashes;
  - [ ] VoiceOver reads all chrome, Dynamic Type at the largest size, 44pt targets, and hardware keyboard on iPad;
  - [ ] account switching inside a platform;
  - [ ] logout from the website's own menu.
- **Rollback:**
  1. Turn the setting off (the tab is hidden; nothing loads).
  2. To remove the feature, revert this change.
  3. Ship a build whose launch calls `removeAll()` once, so no store remains.

## References and supersedes

- [`GWYDION.md`](../../GWYDION.md) §§3, 4, 6, 7, 9, 12; [`AGENTS.md`](../../AGENTS.md); ADR-0001; ADR-0004
- Apple `WKWebsiteDataStore` `dataStoreForIdentifier:` / `removeDataStoreForIdentifier:` /
  `fetchAllDataStoreIdentifiers:` (iOS 17 SDK headers, checked in the iOS 27.2 SDK)
- Snapchat for Web browser support and Discord system requirements ("mobile browsers not supported"), checked
  2026-12-12
- Supersedes: none
