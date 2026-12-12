# ADR-0003: Privacy-safe image pipeline

- **Status / date / owner:** Proposed (issue #16) · 2026-12-12 · Owner: `wckdboy/gwydion` repository owner

## Context and constraints

Rows and the reader should show item images (issue #16). Until now no remote media was fetched.
Constraints from AGENTS.md and GWYDION.md §§5, 12, 13:

- Block remote tracking pixels by default, or disclose remote media loading. Loading an image tells
  its host the reader's IP address and that the item was displayed.
- No UIKit/AppKit/SwiftUI in non-UI packages; never block the main actor with decoding.
- Reject non-HTTPS and private/local network URLs; revalidate every redirect (SSRF).
- Configurable media cache budget, default 500 MB; cascade deletions to caches.
- Respect Low Data Mode; no forced work in constrained conditions.

## Decision

1. **Capture at parse time.** Connectors record images as `Attachment(kind: .image)` with alt text,
   optional `previewURL` (Media RSS `media:thumbnail`, Mastodon `preview_url`, Bluesky `thumb`) and
   declared `width`/`height` (Bluesky's are an aspect ratio only). Sources: Media RSS
   `media:content`/`media:thumbnail`/`media:group`, image enclosures (RSS and Atom), item-level
   `itunes:image`, JSON Feed `image`/`banner_image`/image attachments, and inline `<img>` (`src`,
   then `data-src`, then the first `srcset` candidate) in source order, deduplicated, at most 24.
2. **Policy in Core.** `ImageReferencePolicy` drops non-`https`, `data:`, credentialed URLs, images
   declared ≤ 3 px in either dimension, and well-known tracker endpoints (FeedBurner `~r`/`~ff`,
   `pixel.wp.com`, `stats.wordpress.com`, Mailchimp `list-manage.com/track`, DoubleClick, Google
   Analytics, Facebook `/tr`, `…/pixel…`, `1x1`, `open.gif`, …). Feed images that fail are never stored.
3. **Fetch only through `HTTPClient`.** `ImagePipeline` (actor, GwydionNetworking) validates with
   the strict default `URLSafetyPolicy` regardless of the feed client's local-sources mode, then uses
   `URLSessionHTTPClient` (DNS guard, manual per-hop redirect validation, ephemeral session, no
   cookies). `HTTPRequest` gained `networkAccess` (maps to `allowsConstrainedNetworkAccess` /
   `allowsExpensiveNetworkAccess`) and `requiredContentTypePrefix` (rejects non-`image/*` before the
   body is read). A system refusal for Low Data Mode is `GwydionError.networkRestricted`.
4. **Decode with ImageIO only.** `CGImageSourceCreateThumbnailAtIndex` downsamples to a size bucket
   (64…4096 px longest edge), applies EXIF orientation, never upscales, refuses SVG and sources over
   64 MP. The result is `DecodedImage` (an immutable `CGImage` wrapper, `Sendable`), which SwiftUI
   shows with `Image(decorative:scale:)`.
5. **Two caches.** In-memory LRU bounded by decoded byte cost (default 64 MB) with a synchronous
   lookup for first-frame rendering; on-disk LRU of re-encoded downsampled files in a caller-supplied
   folder (default budget 500 MB), file names are SHA-256 of URL + bucket, written atomically with
   complete-until-first-unlock protection and excluded from backup. `purge(urls:)` and `purgeAll()`
   remove both and cancel in-flight loads; `GwydionStore.cachedMediaURLs(forSourceID:/forAccountID:)`
   lists the URLs to purge on source/account removal, including image URLs a refresh replaced (kept per
   source in `displaced_media`, migration v6, issue #27) and excluding URLs another source still uses.
6. **User control.** Each load takes an `ImageNetworkPolicy`: `.cacheOnly` (the "Load images" setting
   off: never contacts a host), `.respectsLowDataMode` (default) or `.unrestricted` (explicit tap).
7. **Schema.** Migration v4 adds `attachments.preview_url`, `width`, `height` and `position`.

## Alternatives and tradeoffs

- *Load images in a web view or via `AsyncImage`:* no SSRF checks, no size cap, no control over
  cookies or caches. Rejected.
- *`URLCache` for the disk cache:* stores full-size originals keyed by URL in plain text and is not
  purgeable by source. Rejected in favour of a small purpose-built cache.
- *Proxying images through a server:* hides the IP but requires a mandatory backend. Out of scope.
- *Tracker blocklist from a third-party list:* larger coverage, but a new dependency and update
  channel. A short built-in list now; revisit with evidence.

## Consequences and risks

- Showing images discloses IP address and display time to image hosts. Disclosed in the privacy
  policy (2026-12-12) and controllable with "Load images".
- The built-in tracker list is incomplete by nature; unknown trackers above 3 px still load.
- `AddressGuard` keeps its documented DNS re-resolution race (ADR-0001).
- Animated images show their first frame only.
- Removal purges only happen if the composition root calls `purge(urls:)`; the UI change must wire it.

## Verification / rollback

Tests: `ImagePipelineTests`, `ImageDecoderTests`, `ImageCacheTests` (Networking), `ImagePolicyTests`
(Core), `ImageParsingTests` (Connectors), `ImageStorageTests` (Storage, including the v3 → v4 upgrade).
Rollback: stop calling the pipeline (no images load); migration v4 only adds nullable/defaulted
columns and is harmless to leave applied.

## References and supersedes

GWYDION.md §§5, 12, 13; ADR-0001 (module boundaries, SSRF residual risk); ADR-0002 (social
connectors); Mastodon `entities/MediaAttachment`; AT Protocol lexicons `app.bsky.embed.images`,
`app.bsky.embed.recordWithMedia`, `app.bsky.embed.defs#aspectRatio`; Media RSS 1.5.1.
