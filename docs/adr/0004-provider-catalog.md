# ADR-0004: Provider catalog, recognition and Mastodon-compatible servers

- **Status / date / owner:** Proposed (issue #18) · 2026-12-12 · Owner: `wckdboy/gwydion` repository owner.
  YouTube: owner decision 2026-12-12 (issue #29): each user decides, with an opt-in switch in Settings that is off
  by default (see Consequences and risks).

## Context and constraints

The owner asked for many more providers (issue #18): YouTube, Reddit, Lemmy, PeerTube, Pixelfed, Tumblr,
Medium, Substack, GitHub, Hacker News, podcasts and Mastodon-compatible servers. AGENTS.md ("Connectors and
honesty") applies:

- Only public, read-only feeds that the platform documents.
- Check the current official documentation first, and never invent API contracts.
- Never bypass provider restrictions or scrape.
- Closed platforms (X, Instagram, Facebook, TikTok, Threads, LinkedIn) are never native feed sources.

Further constraints:

- All network access goes through the SSRF-safe `HTTPClient`.
- No schema change unless one is needed.
- No third-party discovery service.
- Strings are localized (English and Danish).

## Decision

1. **Catalog.** `ProviderCatalog.recipes` lists the providers offered, in picker order. Each `ProviderRecipe`
   records:
   - the platform;
   - the method (`documentedFeedURL`, `pageAutodiscovery` or `documentedFeedPath`);
   - example inputs;
   - whether account sign-in is also offered;
   - the documentation URLs and the date they were checked.

   `ProviderCatalog.excluded` lists providers that were asked for but are not offered, each with a localized
   reason. Closed platforms are excluded by the charter. They are not listed there; recognition rejects them.

2. **Recognition** (`ProviderRecognizer.recognize`) is pure and offline. It accepts:
   - a URL, with or without a scheme, and with `www.`, `m.` or `mobile.` host prefixes;
   - `@user@server` and `user@server`;
   - `@handle.tld`, `handle.bsky.social` and `did:…`;
   - `!community@instance`;
   - `r/…` and `u/…`.

   It returns one of three results:
   - a `ProviderPlan`: an ordered list of `ResolutionStep`s;
   - `unsupported(name, reason)`;
   - `invalid(reason)`.

   Every URL in a plan has passed `URLValidator.validateFetchURL` with the caller's policy. Private, local,
   plain-HTTP and credential-bearing addresses are therefore refused unless local-source mode is on.

3. **Resolution** (`FeedResolver.resolve`) runs the plan's steps in order and returns the feeds of the first
   step that yields any:
   - `feed`: built offline, with no request.
   - `probe`: fetched, and accepted only if the response parses as a feed.
   - `discoverPage`: the page's `<link rel="alternate">` feeds, using the existing `FeedDiscovery`.
   - `fetchOrDiscover`: the generic fallback, which replaces the logic in `AppModel.discoverFeeds`.

   If nothing is found, it throws "No RSS, Atom or JSON Feed was found". Network, rate-limit and authorization
   errors are rethrown, not hidden.

   Discovered YouTube channel feeds (`/feeds/videos.xml?channel_id=`) are rewritten to the documented form
   (`/xml/feeds/videos.xml?channel_id=`).

4. **Platform identity for display** (`SourcePlatform.identify(feedURL:provider:)`, `Source.platform` and
   `DiscoveredFeed.platform`) is derived from the stored feed URL and provider, so no schema change is needed.
   - `rawValue` is a stable identifier. The UI maps it to its own symbols and colours; the connector layer
     holds neither.
   - `displayName` and `addHint` are localized in the GwydionConnectors catalog.

5. **Content negotiation.** `OpenFeedConnector` sends an `Accept` header that names the source's own format
   first (`FeedAccept.header(preferring:)`). This is needed because some servers serve feeds from page URLs
   and disagree on types, as observed on 2026-12-12:
   - Mastodon hashtag pages answer RSS for `application/rss+xml` first, but HTTP 500 for Atom first.
   - GitHub's documented user timeline (`https://github.com/{user}`, `application/atom+xml`) answers Atom for
     Atom first, but 406 or 410 when RSS or JSON is listed first.

6. **Mastodon-compatible servers.** Before sign-in, `AccountService.beginMastodonLogin` detects the server
   software through NodeInfo on a best-effort basis (`MastodonClient.detectServerSoftware`, `NodeInfoClient`).
   - It requests `/.well-known/nodeinfo`, picks the highest of schema 2.1 or 2.0, and reads `software.name`
     and `software.version`.
   - Both responses are capped at 64 KiB, and the document link must pass `URLValidator`.
   - `PendingMastodonLogin.software` exposes the detected name for display, and `.scopes` holds the scopes
     requested.
   - `AccountService.detectServerSoftware(serverInput:)` detects the software before sign-in starts.

   Behaviour by software:
   - **Mastodon, GoToSocial, Pleroma, Akkoma:** documented compatible. Scopes are `read:statuses read:accounts`.
   - **Pixelfed:** documented compatible, with scope `read`, the narrowest scope its docs list.
   - **Lemmy, PeerTube:** they document their own, different APIs, so sign-in is refused with a clear message
     before app registration.
   - **Unknown software, or no NodeInfo:** sign-in is attempted as Mastodon, which is the previous behaviour.

   App registration now sends `redirect_uris` as a single string. Mastodon documents "String or Array of
   Strings", and GoToSocial and Pixelfed document a string.

**Enforcing availability (added with PR #26; per-user since issue #29).** Platforms the app does not offer (YouTube
while the user has it switched off, Reddit always) are refused at three points. All three read the current setting
through `ProviderAvailabilityGate`, a lock-protected value owned by `ReadingPreferences`, so switching YouTube off in
Settings takes effect for the next request, not the next launch. The image pipeline gets its own client with the same
rule (`ProviderAvailability.refusal(for:)`), which while YouTube is off also refuses YouTube's image and embed hosts
(`ytimg.com`, `ggpht.com`, `youtube-nocookie.com`, `googlevideo.com`):
1. The feed `URLSessionHTTPClient` gets a caller-owned `refusesDestination` rule. It runs before the first request
   and before every redirect hop, so a redirect cannot reach those hosts.
2. The refresh coordinator gets no connector for such sources.
3. Add Source and OPML import skip them and say why.

Sources added earlier keep their cached items and show why they no longer refresh.

## Verified documentation (accessed 2026-12-12)

| Provider | Verdict | Official source | What it establishes |
|---|---|---|---|
| YouTube channel | Offered (user opt-in, off by default) | https://developers.google.com/youtube/v3/guides/push_notifications | "Set the topic URL to `https://www.youtube.com/xml/feeds/videos.xml?channel_id=CHANNEL_ID`"; Atom. `@handle`, `/c/` and `/user/` pages are resolved by the channel page's own `<link rel="alternate">`. |
| YouTube playlist | **Excluded** | same | Playlist feeds (`?playlist_id=`) are not documented by Google. |
| Reddit | **Excluded** | https://support.reddithelp.com/hc/en-us/articles/55472297340308-Changelog-November-10-2026 ; https://support.reddithelp.com/hc/en-us/articles/16160319875092-Reddit-Data-API-Wiki | "Reddit will stop supporting RSS feeds" (ending 13 Nov 2026); the Data API requires registered OAuth clients ("Traffic not using OAuth or login credentials will be blocked"). Recognised so the UI can explain, never fetched. |
| Lemmy | Offered | https://join-lemmy.org/docs/contributors/04-api.html | "RSS/Atom feeds": `/feeds/c/community-name.xml?sort=Hot`, `/feeds/u/<user>.xml?sort=Hot`. Token-bearing private feeds are not used. |
| PeerTube | Offered | https://docs.joinpeertube.org/api-rest-reference/api/video-feeds | `/feeds/videos.{format}` with `videoChannelName`, `accountName` and related parameters; "we focus on making `rss` the most feature-rich". |
| Medium | Offered | https://help.medium.com/hc/en-us/articles/214874118-Using-RSS-feeds-of-profiles-publications-and-topics | "Medium provides RSS feeds for user profiles, publications, and topic pages": `medium.com/feed/@user`, `<user>.medium.com/feed`, `medium.com/feed/<publication>`, `…/tagged/<tag>`, `medium.com/feed/tag/<tag>`. Paywalled stories are not full text. |
| Substack | Offered | https://support.substack.com/hc/en-us/articles/360038239391-Is-there-an-RSS-feed-for-my-publication | "You can find the RSS feed for your publication at https://your.substack.com/feed". Custom domains use generic discovery. |
| Tumblr | Offered (autodiscovery) | https://help.tumblr.com/knowledge-base/customizing-your-theme/ | Blogs have an RSS feed ("Truncate RSS feed…"). The URL pattern is not documented, so the blog page's advertised feed is used, not a constructed URL. |
| GitHub | Offered | https://docs.github.com/en/rest/activity/feeds | `GET /feeds` documents `user_url` `https://github.com/{user}` as `application/atom+xml`, used as the user activity feed. Repository `releases.atom` and `tags.atom` are not documented, so they come from the releases page's own `<link rel="alternate">`. |
| Hacker News | Offered (autodiscovery) | https://news.ycombinator.com/ | The front page advertises `<link rel="alternate" type="application/rss+xml" href="rss">`. Nothing else is documented, so only the advertised front-page feed is used. |
| Bluesky profile | Offered (autodiscovery) | https://bsky.app/profile/bsky.app/post/3kh5rjl6bgu2i (official @bsky.app account, 2023-12-22) | "RSS feeds for profiles! … pasting your profile link into your RSS feed reader and it will automatically be discovered." The `/rss` path is only taken from the page. Custom feeds and lists have no public feed. |
| Mastodon profile | Offered (autodiscovery) | https://docs.joinmastodon.org/user/network/ | "Every account and tag page provide an RSS feed … auto-discoverable from the account and tag pages." Hashtag pages fall to generic discovery (no platform claim). |
| Apple Podcasts | **Excluded** | https://performance-partners.apple.com/search-api | The Lookup endpoint is documented (about 20 calls per minute), but the `feedUrl` field and the podcasts.apple.com URL shape are not. Users paste the show's RSS feed, which generic resolution handles. |
| NodeInfo | Used | https://nodeinfo.diaspora.software/protocol.html ; schemas 2.0 and 2.1 (github.com/jhass/nodeinfo) | `/.well-known/nodeinfo` JRD links; "follow the link matching the highest schema version it supports"; `software.name` `^[a-z0-9-]+$`. |
| Mastodon apps | Used | https://docs.joinmastodon.org/methods/apps/ | `redirect_uris`: "String or Array of Strings". |
| GoToSocial | Compatible | https://docs.gotosocial.org/en/latest/api/authentication/ ; https://docs.gotosocial.org/en/latest/api/swagger.yaml | `/api/v1/apps` (`redirect_uris` is a string), `/oauth/authorize`, `/oauth/token`, `/oauth/revoke`, `verify_credentials` (`read:accounts`), `timelines/home` (`read:statuses`). Scoped tokens require 0.19.0 or later. |
| Pixelfed | Compatible (scope `read`) | https://developers.pixelfed.org/api ; …/api/authentication ; …/api/timelines | The API "follows the Mastodon client API". Apps, authorize, token, `verify_credentials` and home timeline are labelled "Mastodon compatible", with "Scope read". There is a custom-scheme redirect example. `/oauth/revoke` is not documented, so revocation is best effort, as for any server. |
| Pleroma | Compatible (general claim) | https://docs.pleroma.social/backend/development/API/differences_in_mastoapi_responses/ ; …/API/nodeinfo/ | "generally compatible with the Mastodon 2.7.2 API"; "hierarchical OAuth scopes, just like Mastodon". NodeInfo `name` is `pleroma`. |
| Akkoma | Compatible (general claim) | https://docs.akkoma.dev/stable/development/API/differences_in_mastoapi_responses/ ; …/API/nodeinfo/ | "generally compatible with the Mastodon 2.7.2 API". Its NodeInfo example reports `name: "pleroma"` with an akkoma.dev `repository`, which is how it is told apart. |
| Lemmy, PeerTube (sign-in) | Refused | Lemmy and PeerTube API docs above | Each documents its own API, not the Mastodon client API. Their NodeInfo names (`lemmy`, `peertube`) were observed on public servers. |

The `software.name` values `mastodon`, `gotosocial` and `pixelfed` are not stated in those projects' docs.
They come from the NodeInfo implementations in the projects' official source repositories and match what
public servers report. They are used only to choose a display name and the documented scope set. A wrong
match fails safe: an unknown name is treated like no NodeInfo at all.

Not verified, so not claimed: Friendica, Iceshrimp, Misskey and Sharkey. They fall into "unknown software",
and sign-in is attempted as before. None of the compatible servers document PKCE or `force_login`. Unknown
parameters are ignored by OAuth servers, and the client secret still authenticates the token request, as in
ADR-0002 for Mastodon versions before 4.3.

## Alternatives and tradeoffs

- **Constructing undocumented URLs** such as `<blog>.tumblr.com/rss`, `releases.atom`, `/@user.rss` or
  `bsky.app/profile/x/rss`. These work today, but they are not contracts. Rejected in favour of each page's
  own autodiscovery, which costs one page fetch.
- **A `platform` column on `sources`.** It would need a migration. Identity is derived from the URL instead.
  Self-hosted platforms are recognised by documented paths (`/feeds/c/`, `/feeds/videos.`) on any host.
- **NodeInfo to tell Lemmy from PeerTube for `/c/<name>`.** It costs two requests, and neither project
  documents its `software.name`. Probing the documented feed path and accepting only a parsed feed is
  simpler and equally honest.
- **Sending Mastodon's granular scopes to Pixelfed and hoping they work.** Pixelfed's docs list only `read`,
  so `read` is requested. It is broader than `read:statuses read:accounts`, but still read-only.

## Consequences and risks

- **YouTube terms (decided 2026-12-12: the user decides, issue #29).** YouTube's robots.txt disallows
  `/feeds/videos.xml` for all user agents; it does not disallow the documented `/xml/feeds/` path. YouTube's Terms
  forbid "automated means … except … public search engines". A feed reader fetching a channel feed the user chose,
  which the channel page advertises, is ordinary user-agent behaviour, not crawling. The owner chose to leave the
  call to each user rather than decide for everyone: YouTube is off by default; Settings → YouTube explains the
  robots.txt and Terms situation and asks for confirmation before switching it on. While it is off, YouTube is not
  in the picker, YouTube links are refused with a pointer to the setting, OPML entries are skipped and existing
  YouTube sources are kept but not refreshed. Removing YouTube entirely remains one line in `ProviderCatalog`.
- **Self-hosted labels are heuristics.** A non-Lemmy site serving `/feeds/c/…`, or a non-Mastodon site with
  `/@name.rss`, would be labelled Lemmy or Mastodon. The label is display only and never changes behaviour.
- **Platform pages can change.** Autodiscovery depends on each page keeping its `<link rel="alternate">`. If
  that breaks, resolution falls back to "No feed found", never to scraping.
- **Server variation.** Pixelfed access tokens carry `expires_in` and a refresh token. Gwydion does not refresh
  Mastodon tokens, so an expired token shows as "sign in again" (HTTP 401). Pleroma and Akkoma add the
  visibility values `local` and `list`; the mapper drops only `direct`.
- **Unverified flows.** Device sign-in to GoToSocial, Pixelfed, Pleroma and Akkoma servers is **unverified**
  (needs real accounts), like the Mastodon flow in ADR-0002.
- **Privacy policy.** The policy in `site/privacy/` is updated in this change. It now covers resolving links
  of well-known services, the NodeInfo request, and the Pixelfed `read` scope.

## Verification / rollback

- `swift test`:
  - recognition table for every platform and its edge cases: host prefixes, trailing slashes, query strings,
    invalid and unsafe input, local-source mode;
  - resolution with stubbed HTTP: documented feed with no fetch, YouTube rewrite, GitHub releases and tags,
    Lemmy and PeerTube probes, generic fallback, private links dropped, error propagation;
  - the `Accept` header;
  - NodeInfo parsing and SSRF refusal;
  - Pixelfed scope and incompatible-software refusal through `AccountService`;
  - catalog consistency and Danish strings.
- `./.agents/bin/eng verify --profile fast`.
- Rollback: the change is additive apart from the `Accept` header and the `redirect_uris` string form. Both are
  documented forms, and reverting them restores the previous requests. There is no schema change.

## References and supersedes

- GWYDION.md §§3, 8, 12. ADR-0001, ADR-0002. Issue #18. Supersedes: none.
