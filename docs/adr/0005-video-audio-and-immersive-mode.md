# ADR-0005: Video and audio playback, and immersive edition mode

- **Status / date / owner:** Proposed (issue #44) · 2026-12-12 · Owner: `wckdboy/gwydion` repository owner

## Context and constraints

The owner asked for "more TikTok / full screen posts, embedded video/images" (issue #44). Until now only images
were shown (ADR-0003); video and audio were stored as metadata and never loaded. Constraints from AGENTS.md and
GWYDION.md §§1, 4, 5, 11, 12:

- Editions are finite and chronological: no infinite scroll, engagement ranking, autoplay chains or nags.
- Loading media discloses the reader's IP address to its host; respect "Load images" and Low Data Mode, never
  use `http`, send no cookies or referrer, and do not cache media on disk unless purges are handled.
- No third-party dependencies; domain packages stay free of SwiftUI/UIKit.

## Decision

1. **Capture.** Connectors store video and audio as `Attachment(kind: .video/.audio)` with the poster in
   `previewURL`, plus the declared `mimeType`, `width`/`height` and `durationSeconds` (migration v7 adds
   `attachments.mime_type` and `duration_seconds`). Sources: RSS `enclosure` (with item-level `media:thumbnail` as
   poster and `itunes:duration`), Media RSS `media:content` (nested `media:thumbnail` as poster, `duration`) and
   `media:group` (one video per group, preferring an AVFoundation-playable rendition over WebM/Ogg; the group
   thumbnail is the poster), Atom `link rel="enclosure"`, JSON Feed attachments (`duration_in_seconds`; the item
   `image` becomes the video's poster), Mastodon `video`/`gifv`/`audio` (`preview_url`,
   `meta.original.duration`), and Bluesky `app.bsky.embed.video#view` (HLS `playlist`, `thumbnail`, `alt`,
   `aspectRatio`), also inside `recordWithMedia`.
2. **Policy in Core.** `MediaReferencePolicy.playableURL` admits only `https` URLs with a host, no credentials,
   no private/local host and not the reserved `.invalid` name. Video/audio that fail are stored as plain links,
   never as media. `MediaPlaybackPolicy.decide` is a pure function of the "Load images" and "Play video"
   settings, the network path (`NWPath.isExpensive` / `isConstrained`) and an explicit "Play anyway".
3. **Setting.** A separate "Play video" picker in Settings → Images and video: *On Wi-Fi* (default), *On Wi-Fi
   and cellular*, *Ask each time*. Separate from "Load images" because a stream costs far more data than a
   poster and plays for minutes; posters still follow "Load images". "Load images" off also holds back video and
   audio. Low Data Mode always holds them back. A held-back tap shows "Video not loaded — tap to play" with the
   reason and "Play anyway" (which also permits constrained paths: an explicit second tap).
4. **Playback.** Only after a tap: `AVURLAsset` with `AVURLAssetHTTPCookiesKey: []`, the decision's
   `AVURLAssetAllowsExpensiveNetworkAccessKey` / `AllowsConstrainedNetworkAccessKey`, the app's User-Agent, and
   `actionAtItemEnd = .pause`. Shown with `AVPlayerViewController` (iOS) or `VideoPlayer` (macOS). Streaming
   only, no disk cache, so there is nothing to purge beyond the poster, which the image pipeline already purges.
   Playback stops when its page or view leaves the screen. Picture in Picture stays off: it needs the
   background-audio capability, which is not declared.
5. **Immersive mode.** Today's toolbar offers "Full screen" for the current edition: a vertically paged
   (`scrollTargetBehavior(.paging)`) view of the edition's visible entries, frozen when it opens, ending on a
   completion page. Paging never changes state; Mark read / Skip advance to the next unread entry like the
   reader. The end page says "You're caught up with this edition." or how many entries are still unread, and
   offers no further reading.
6. **Image viewer.** Tapping an image in the reader or an immersive page opens a full-screen viewer (pinch and
   double-tap zoom, gallery paging, swipe down to dismiss, alt text shown).
7. **Demo media.** Demo items carry synthetic images on the reserved host `demo.gwydion.invalid`, drawn on the
   device by `DemoMediaHTTPClient`, which wraps the image pipeline's client; the demo video is poster-only and is
   refused by `MediaReferencePolicy`, so demo mode still makes no network requests.

## Alternatives and tradeoffs

- *Rename "Load images" to "Load images and video":* one switch, but no way to keep posters while avoiding
  cellular streams. Rejected for a separate picker.
- *Autoplay muted video in immersive mode:* closer to vertical-video apps, but it streams without consent and
  invites endless viewing. Rejected.
- *Download video to a disk cache:* faster replays, but needs purge-on-removal, a budget and file protection.
  Rejected for now; streaming only.
- *WKWebView embeds:* scripts, cookies and trackers. Rejected.

## Consequences and risks

- AVFoundation follows redirects and resolves hosts itself; the app cannot re-validate each hop as the image
  client does (ATS still forbids `http`). The initial URL is validated; a public host redirecting to a private
  address remains a residual SSRF risk, as with ADR-0001's DNS race.
- Cookies: `AVURLAssetHTTPCookiesKey` is empty and the app never writes cookies to the shared store (every client
  is ephemeral), so none are sent; cookies a media server sets during playback may land in the shared store.
- Playback of real streams (MP4, HLS from Bluesky), cellular behaviour and PiP are not covered by automated tests.

## Verification / rollback

Tests: `MediaPolicyTests` (Core), `VideoParsingTests` and `DemoMediaTests` (Connectors), `MediaStorageTests`
(Storage, v6 → v7 upgrade), `GwydionImmersiveUITests` (open immersive mode, page, reach completion, open the
viewer, the held-back video state). Rollback: remove the Today button and the media views; migration v7 only
adds nullable columns.

## References and supersedes

ADR-0003 (image pipeline; extended, not superseded). Mastodon `entities/MediaAttachment`; AT Protocol lexicon
`app.bsky.embed.video`, `app.bsky.embed.recordWithMedia`; Media RSS 1.5.1; JSON Feed 1.1; Apple AVFoundation
`AVURLAsset` options.
