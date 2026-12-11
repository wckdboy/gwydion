<img src="assets/icon.png" width="64" height="64" alt="">

# Gwydion

> The world, distilled.

A local-first, chronological, finite reading inbox for RSS, Atom and JSON Feed on iPhone and iPad.
No account, server, analytics or remote AI. See [`GWYDION.md`](GWYDION.md) for the product and
engineering specification and [`AGENTS.md`](AGENTS.md) for the repository charter.

**Status:** Phase 1 (native foundation) complete; Phase 2 (Mastodon and Bluesky) implemented and awaiting real-account device testing. Not released.

## What works today

- Add feeds by URL (with standard `<link rel="alternate">` discovery) or OPML import; OPML export.
- Refresh with conditional GET, per-source health, `Retry-After` back-off and failure isolation.
- **Today:** a frozen, chronological edition with an explicit end. Read, skip, undo, save; new
  arrivals wait behind a banner. Muted keywords move items to *Filtered* with the reason shown.
- Offline reader for sanitized, script-free text. Remote images are never loaded.
- Saved items with notes and tags, exported as JSON or Markdown. Offline full-text search (SQLite FTS5).
- Demo mode with synthetic feeds and no network access.
- Mastodon and Bluesky: read-only home/following timelines via the provider's own sign-in page (OAuth with PKCE; Bluesky with PAR and DPoP). Tokens live in the Keychain. *Not yet verified against real accounts.*
- English and Danish.

## Build

Requirements: Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
swift test                         # package unit/contract/integration tests (macOS)
xcodegen generate                  # creates Gwydion.xcodeproj (git-ignored)
open Gwydion.xcodeproj             # run the Gwydion scheme on an iOS simulator
./.agents/bin/eng verify --profile full   # the full gate, including simulator UI tests
```

License: [MPL-2.0](LICENSE). Website: [gwydion.app](https://gwydion.app); its static source and Cloudflare deploy notes are in [`site/`](site/README.md).
