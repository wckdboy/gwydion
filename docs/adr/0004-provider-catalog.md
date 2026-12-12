# ADR-0004: Provider catalog, recognition and Mastodon-compatible servers

- **Status / date / owner:** Proposed (issue #18; extended by issues #30 and #36) · 2026-12-12 · Owner: `wckdboy/gwydion`
  repository owner. YouTube: owner decision 2026-12-12 (issue #29): each user decides, with an opt-in switch in
  Settings that is off by default (see Consequences and risks). Services whose robots.txt disallows feeds (Flickr,
  Lobsters, Stack Exchange, Wikipedia, Codeberg): owner decision 2026-12-12 (issue #36), "Give them a switch": one
  opt-in switch each, off by default, enforced like YouTube.

## Context and constraints

The owner asked for many more providers (issue #18): YouTube, Reddit, Lemmy, PeerTube, Pixelfed, Tumblr,
Medium, Substack, GitHub, Hacker News, podcasts and Mastodon-compatible servers. AGENTS.md ("Connectors and
honesty") applies:

- Only public, read-only feeds that the platform documents.
- Check the current official documentation first, and never invent API contracts.
- Never bypass provider restrictions or scrape.
- Closed platforms (X, Instagram, Facebook, TikTok, Threads, LinkedIn) are never native feed sources.

Issue #30 asked for a second round: more public, read-only sources whose feed URL or feed autodiscovery the
platform documents itself. Each candidate's official documentation and robots.txt were checked on 2026-12-12.
Those that verified were added; those that ended their feeds are excluded with a reason; those whose robots.txt
disallows the feed path were excluded at first and are now a per-user opt-in (issue #36); those with no official documentation are left out (generic discovery still finds a
feed their pages advertise, without any platform claim). The round-2 rows are in the table below.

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

**Enforcing availability (added with PR #26; per-user since issue #29; robots.txt services since issue #36).**
Platforms the app does not offer (YouTube while the user has it switched off, each robots.txt service in
`SourcePlatform.robotsOptIn` while switched off, Reddit always) are refused at three points. All three read the current
settings through `ProviderAvailabilityGate`, a lock-protected value owned by `ReadingPreferences`, so switching a
service off in Settings takes effect for the next request, not the next launch. The image pipeline gets its own client
with the same rule (`ProviderAvailability.refusal(for:)`, composed by `AppModel.destinationRule`), which while YouTube
is off also refuses YouTube's image and embed hosts (`ytimg.com`, `ggpht.com`, `youtube-nocookie.com`,
`googlevideo.com`). A robots.txt service is identified by its domains, subdomains included
(`SourcePlatform.robotsDomains`), so any URL on them is refused while it is off, whatever the path; separate CDN
domains (`staticflickr.com`, `upload.wikimedia.org`, `sstatic.net`) are not its domains and follow the image setting:
1. The feed `URLSessionHTTPClient` gets a caller-owned `refusesDestination` rule. It runs before the first request
   and before every redirect hop, so a redirect cannot reach those hosts.
2. The refresh coordinator gets no connector for such sources.
3. Add Source and OPML import skip them and say why.

Sources added earlier keep their cached items and show why they no longer refresh. Choices are stored on the device in
`UserDefaults` (`providers.youTube.enabled`, and `providers.robotsOptIns.enabled` as the services' stable
`SourcePlatform` raw values; unknown values are ignored).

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
| WordPress.com | Offered | https://wordpress.com/support/feeds/ ; https://developer.wordpress.org/advanced-administration/wordpress/feeds/ | "To view the RSS feed URL of your site, add /feed/ to the end of your website's URL"; category, tag and author archives: "https://yourgroovydomain.com/category/features/feed/" and likewise `/tag/…/feed/`, `/author/…/feed/`. Built offline for `*.wordpress.com`; self-hosted WordPress and custom domains use generic discovery. robots.txt does not disallow `/feed/`. |
| Blogger | Offered | https://support.google.com/blogger/answer/97933 | "Atom 1.0: http://blogname.blogspot.com/feeds/posts/default"; label feeds "…/feeds/posts/default/-/[label]". Built offline for `*.blogspot.com` over HTTPS (ATS; blogspot serves HTTPS). |
| Ghost(Pro) | Offered | https://ghost.org/help/where-can-i-find-my-rss-feed/ | "adding /rss/ to most URLs on your Ghost publication produces an automatically generated rss feed": main index `/rss/`, `/author/<name>/rss/`, `/tag/<name>/rss/`. Built offline for `*.ghost.io`; Ghost on a custom domain uses generic discovery. Private sites have no public feed. |
| Bear Blog | Offered | https://docs.bearblog.dev/rss-and-atom-feeds/ | "Atom feed https://<your-blog>.bearblog.dev/feed/"; "Feeds filtered by a tag can be accessed with the query parameter q". |
| Micro.blog | Offered | https://help.micro.blog/t/feeds/94 | "https://username.micro.blog/feed.xml — Posts for the published microblog"; "…/categories/my-category/feed.xml". A blog's subdomain need not match the username, so `micro.blog/<user>` uses the profile page's advertised feed. Timeline and mentions feeds are not offered (they are another person's view). |
| Write.as / WriteFreely | Offered | https://writefreely.org/docs/v0.17.0/writer/following | "To access a WriteFreely blog's RSS feed, add "/feed/" to the end of the blog's URL"; hashtag feeds likewise. Write.as runs WriteFreely; built offline for `write.as/<blog>`; self-hosted WriteFreely uses generic discovery. |
| GitLab | Offered (autodiscovery) | https://docs.gitlab.com/user/project/releases/ ; https://docs.gitlab.com/security/tokens/ | "GitLab provides an RSS feed of a project's releases"; "GitLab provides RSS feeds in the following places: … Project activity, Group activity, User activity … Tags, Releases". The URLs are not documented, so they come from the releases page and the user or group page's own `<link rel="alternate">`. Token-bearing feeds are never used. robots.txt does not disallow releases or `.atom`. |
| arXiv | Offered | https://info.arxiv.org/help/rss.html | "The URL for each category … is constructed by appending the category name to https://rss.arxiv.org/rss/"; subject classes after "a period (.)"; several categories joined with "+". The page asks readers to review the API Terms of Use; one feed polled by one reader is within them. |
| PyPI | Offered | https://docs.pypi.org/api/feeds/ | "Project Releases Feed … Feed URL: https://pypi.org/rss/project/<project_name>/releases.xml". robots.txt does not disallow `/rss/`. |
| itch.io | Offered | https://itch.io/docs/api/overview | "For any browse page URL … you can append .xml to the end of the URL to get access to an RSS feed"; "Latest games uploaded: http://itch.io/feed/new.xml" (used, over HTTPS, for the home page). Creator subdomains document no feed and use generic discovery. |
| GoToSocial profile | Offered (documented path) | https://docs.gotosocial.org/en/latest/user_guide/rss/ | "When enabled, the RSS feed for your account will be available at https://[your-instance-domain]/@[your_username]/feed.rss"; off by default. `@user@server` and `/@user` plans probe this path after the Mastodon profile page, and accept it only if it parses as a feed. |
| Vimeo | **Excluded** | https://help.vimeo.com/hc/en-us/articles/12427942328209-Deprecated-APIs-libraries-and-upload-methods | "These feeds have been discontinued due to low usage." |
| Flickr | Offered (user opt-in, off by default; autodiscovery) | https://www.flickr.com/services/feeds/ ; https://www.flickr.com/robots.txt | Feeds are documented ("feeds are linked to throughout the site"), but robots.txt has `User-agent: *` / `Disallow: /`. The pasted page's advertised feed, or a pasted feed address, is used; nothing is constructed. Domains `flickr.com`, `flic.kr`. |
| Lobsters | Offered (user opt-in, off by default; autodiscovery) | https://lobste.rs/about ; https://lobste.rs/robots.txt | "Per-tag, multi-tag and site-wide RSS feeds are available to the public", but robots.txt has `User-agent: *` / `Disallow: /`. The URLs are not documented, so the page's advertised feed (or a pasted feed address) is used. |
| Stack Exchange | Offered (user opt-in, off by default; autodiscovery) | https://stackoverflow.com/robots.txt | `User-agent: *` / `Disallow: /` (with `Content-signal: search=no`). Covers Stack Overflow, `*.stackexchange.com`, Super User, Server Fault, Ask Ubuntu and MathOverflow. No feed URL documentation was found (help pages refused automated access), so only the page's advertised feed or a pasted feed address is used. |
| Wikipedia and Wikimedia projects | Offered (user opt-in, off by default; autodiscovery; one switch covers wikipedia.org and the sister projects wiktionary, wikinews, wikiquote, wikisource, wikibooks, wikiversity, wikivoyage, wikidata, wikimedia.org and mediawiki.org, which serve the same robots.txt rule — `upload.wikimedia.org` images excluded; Stack Exchange also covers stackapps.com — review of PR #45) | https://www.mediawiki.org/wiki/Extension:FeaturedFeeds/WMF_deployment ; https://www.mediawiki.org/wiki/Extension:FeaturedFeeds ; https://en.wikipedia.org/robots.txt | Featured feeds (`featured`, `potd`, `onthisday`, …) are served by `/w/api.php?action=featuredfeed`, and robots.txt disallows `/w/` for all agents. "The feeds are added to site's main page", so a language site (`<lang>.wikipedia.org`, mobile `m.` included) resolves through its main page's `<link rel="alternate">`; a pasted `/w/…` feed address is used as is. |
| Codeberg | Offered (user opt-in, off by default; autodiscovery) | https://codeberg.org/robots.txt | `Disallow: /*.atom$` and `Disallow: /*.rss$`. Forgejo and Gitea do not document their feed URLs (Gitea documents only the `ENABLE_FEED` switch), so Codeberg pages' advertised feeds are used, and self-hosted servers use generic discovery. Domain `codeberg.org` only (`codeberg.page` sites are users' own). |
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

**Left out in round 2 (no official documentation found on 2026-12-12):** DEV Community (its help documents only
importing a blog's RSS into DEV), Hashnode, Letterboxd (its help and API pages refused automated access, so they
could not be checked), Steam news, Pixelfed and Misskey or Sharkey profile feeds, Mbin and PieFed magazine feeds,
and Forgejo or Gitea feed URLs. Pages of these that advertise a feed with `<link rel="alternate">` are still found
by generic discovery and labelled "Website". Podcasts stay with generic resolution: there is no platform to
recognise beyond the RSS feed itself.

**Robots.txt services are a per-user opt-in (owner decision 2026-12-12, issue #36: "Give them a switch").** Flickr,
Lobsters, Stack Exchange, Wikipedia and Codeberg have `SourcePlatform` cases (badges, picker tiles, recognition) and
are listed in `SourcePlatform.robotsOptIn`. Settings → "Services that ask not to be fetched" has one switch each, off
by default. Turning one on first shows an alert: the service's robots.txt asks automated programs not to fetch its
feed addresses; Gwydion fetches only the feeds the user adds, like any feed reader, and fetching shows the service the
user's IP address. Turning one off is immediate. While a service is off it is enforced exactly like YouTube (see
"Enforcing availability"): not in the picker, its links are refused at Add Source with "<name> is turned off because its
robots.txt asks programs not to fetch its feeds. You can turn it on in Settings → Services that ask not to be fetched."
(also listed under "Why some services are missing"), OPML entries are skipped and counted as unavailable, the feed and
image clients refuse its domains before the first request and every redirect, and existing sources are kept but not
refreshed, with the same reason in Sources. Recognition constructs nothing for these services: it plans the pasted
address itself, or the feeds its page advertises (`fetchOrDiscover`), and for Wikipedia the language site's main page.
`ProviderCatalog.excluded` no longer lists them.

Feed autodiscovery now decodes HTML entities in `href` values (`&amp;`), as browsers do; Wikipedia's main page
escapes the query strings of its featured-feed links.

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
- **Robots.txt services (decided 2026-12-12: the user decides, issue #36).** Each service's robots.txt disallows the
  feed paths for all user agents (table above). The same reasoning as YouTube applies: a reader fetching a feed the user
  chose, at the user's pace, is user-agent behaviour rather than crawling, but the services asked otherwise, so the
  owner left the call to each user with one switch per service, off by default and explained before it can be turned
  on. Removing a service entirely remains one line in `SourcePlatform.robotsOptIn` plus its recipe.
- **Self-hosted labels are heuristics.** A non-Lemmy site serving `/feeds/c/…`, or a non-Mastodon site with
  `/@name.rss`, would be labelled Lemmy or Mastodon; likewise `/@name/feed.rss` is labelled GoToSocial, and any
  `*.itch.io` feed itch.io. The label is display only and never changes behaviour.
- **Extra request for fediverse handles.** When a profile page advertises no feed, the GoToSocial path is probed
  once more on the same server before "No feed found". A Mastodon page that advertises its feed stops there.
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
    invalid and unsafe input, local-source mode; round 2 adds each input form of the new providers, reserved
    service hosts and paths, and the excluded platforms (`Provider recognition, round 2`);
  - round-2 resolution with stubbed HTTP: documented feeds with no fetch, GitLab and Micro.blog page discovery,
    the GoToSocial probe, and exclusions that throw without a request (`Provider resolution, round 2`);
  - resolution with stubbed HTTP: documented feed with no fetch, YouTube rewrite, GitHub releases and tags,
    Lemmy and PeerTube probes, generic fallback, private links dropped, error propagation;
  - the `Accept` header;
  - NodeInfo parsing and SSRF refusal;
  - Pixelfed scope and incompatible-software refusal through `AccountService`;
  - catalog consistency and Danish strings;
  - robots.txt services (issue #36): recognition of each service and subdomain with no constructed URLs, Wikipedia's
    main-page plan, Lobsters and Wikipedia resolution with stubbed HTTP, escaped `href` decoding;
  - `GwydionFeaturesTests`: `ProviderAvailability` refusals for hosts and subdomains with each service off and on,
    preferences persistence and the gate mirror, Add Source refusal without a request, OPML skip counts, refresh
    returning `unsupported` for kept sources, and the app's real `URLSessionHTTPClient` refusing a redirect to a
    service that is off (stub `URLProtocol`).
- `GwydionFiltersProvidersUITests.testRobotsServicesOptIn`: off by default, the alert asks first, then a Lobsters link
  is recognised and Find is enabled while Stack Exchange stays refused (stops before the network).
- `./.agents/bin/eng verify --profile fast`.
- Rollback: the change is additive apart from the `Accept` header and the `redirect_uris` string form. Both are
  documented forms, and reverting them restores the previous requests. There is no schema change.

## References and supersedes

- GWYDION.md §§3, 8, 12. ADR-0001, ADR-0002. Issues #18, #29, #30 and #36. Supersedes: none.
