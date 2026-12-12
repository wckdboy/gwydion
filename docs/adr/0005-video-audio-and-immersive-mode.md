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
4. **Preflight.** After a tap and before any player exists, `MediaPreflight` (GwydionNetworking) checks the stream:
   `MediaReferencePolicy`, `ProviderAvailability.refusal(for:)` (YouTube while off, Reddit including `*.redd.it`),
   and the DNS check (`AddressGuard`); then a `GET` with `Range: bytes=0-1` through the strict
   `URLSessionHTTPClient`, which revalidates and resolves every redirect hop and refuses switched-off providers on
   each hop. The player gets the final URL. An HLS playlist (`.m3u8`, an `mpegurl` MIME type, or a probe that
   answers with one) is fetched through the same client and every URI in it (segments, `EXT-X-KEY`, `EXT-X-MAP`,
   `EXT-X-MEDIA`, variants, I-frame playlists, session data, content steering), resolved against the playlist URL,
   must pass the same checks; variant and rendition playlists (at most 24) are fetched and checked one level deep,
   deeper nesting, non-`https` key schemes and `EXT-X-DEFINE` variables are refused. Refusal shows "This video
   can't be played safely. Open the original."; a network failure shows "couldn't be loaded" with Try again.
5. **Playback.** Only after a tap and a passed preflight: `AVURLAsset` with `AVURLAssetHTTPCookiesKey: []`, the decision's
   `AVURLAssetAllowsExpensiveNetworkAccessKey` / `AllowsConstrainedNetworkAccessKey`, the app's User-Agent, and
   `actionAtItemEnd = .pause`. Shown with `AVPlayerViewController` (iOS) or `VideoPlayer` (macOS). Streaming
   only, no disk cache, so there is nothing to purge beyond the poster, which the image pipeline already purges.
   Playback stops when its page or view leaves the screen or a sheet or the image viewer covers it. On tap the
   audio session becomes `.playback` / `.moviePlayback` (sound with the silent switch on) and is deactivated with
   `.notifyOthersOnDeactivation` on stop. GIF-style clips (`Attachment.loops`: Mastodon `gifv`, Bluesky
   `presentation: "gif"`, migration v8) loop muted with `AVPlayerLooper`, without controls, in an `.ambient`
   session, still only after a tap. Picture in Picture (owner decision 2026-12-12, issue #50): videos with
   controls allow PiP, started by the user or automatically when the user leaves the app while a tapped video
   plays. The app declares the `audio` background mode for this only; nothing starts playing on its own. A player
   in PiP outlives its inline view (`PictureInPictureKeeper`) and stops, releasing the audio session, when PiP
   closes. Muted looping clips have no controls and no PiP. `HTTPCookieStorage.shared` refuses all cookies (nothing in the app uses it).
6. **Immersive mode.** Today's toolbar offers "Full screen" for the current edition: a vertically paged
   (`scrollTargetBehavior(.paging)`) view of the edition's visible entries, frozen when it opens, ending on a
   completion page. Paging never changes state; Mark read / Skip advance to the next unread entry like the
   reader. The end page says "You're caught up with this edition." or how many entries are still unread, and
   offers no further reading. Portrait, square and undeclared media (ratio ≤ 1.25) fill the page; wider media is
   centred on the whole page over a blurred (24), darkened copy of itself. A compact glass panel holds source, time,
   title, two lines of summary (tap for more) and Mark read / Skip; Save, Share and Open article sit on a vertical
   glass rail on the trailing edge. Keyboard shortcuts apply to the page on screen only.
7. **Image viewer.** Tapping an image in the reader or an immersive page opens a full-screen viewer (pinch and
   double-tap zoom, gallery paging, swipe down to dismiss, alt text shown). Decoding is capped at 4096 px on the long
   edge; immersive pages decode for the area the image occupies.
8. **Demo media.** Demo items carry synthetic images on the reserved host `demo.gwydion.invalid`, drawn on the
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

- DNS and redirects: AVFoundation resolves hosts and follows redirects itself, so the preflight does both first, with
  the same checks as the feed and image clients. Time-of-check/time-of-use race (residual): the player fetches
  again after the preflight. A server could answer the player differently (a new redirect, a changed live
  playlist, a media playlist rotated after the check), and DNS can change between the check and the player's
  connection (as with ADR-0001's DNS race, a short-TTL attacker could rebind). The preflight raises the bar from
  "any public URL" to "a server that behaves differently for a second request"; it does not make AVPlayer's
  connections themselves SSRF-safe. ATS still forbids `http`.
- Playlists are checked one level deep. A long VOD playlist costs one fetch per variant before playback; live
  playlists that change later are not re-checked.
- Cookies: `AVURLAssetHTTPCookiesKey` is empty and the shared cookie store accepts none, so media servers can neither
  read nor set cookies. The system player adds a per-playback session identifier (`X-Playback-Session-Id`) to HLS
  requests; the privacy policy says so.
- Playback of real streams (MP4, HLS from Bluesky), the preflight against real CDNs, GIF-style looping, the audio
  session with the silent switch, cellular behaviour and PiP are not covered by automated tests (the preflight and
  playlist checker are unit-tested with stub HTTP and DNS).

## Verification / rollback

Tests: `MediaPolicyTests` (Core), `VideoParsingTests` and `DemoMediaTests` (Connectors), `MediaPreflightTests`
(Networking: DNS, redirects, HLS URIs), `ImmersiveRulesTests` (Features: fill rule, decode size, first unread,
provider gate), `MediaStorageTests` (Storage, v6 → v8 upgrade), `GwydionImmersiveUITests` (open immersive mode, page, reach completion, open the
viewer, the unavailable video state, the panel below the top bar at the largest text size). Rollback: remove the Today button and the media views; migrations v7 and v8
only add columns.

## References and supersedes

ADR-0003 (image pipeline; extended, not superseded). Mastodon `entities/MediaAttachment`; AT Protocol lexicon
`app.bsky.embed.video`, `app.bsky.embed.recordWithMedia`; Media RSS 1.5.1; JSON Feed 1.1; Apple AVFoundation
`AVURLAsset` options.
