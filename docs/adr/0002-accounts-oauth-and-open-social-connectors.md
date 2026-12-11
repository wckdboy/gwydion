# ADR-0002: Accounts, OAuth and open social connectors (Mastodon, Bluesky)

- **Status / date / owner:** Accepted (Phase 2) · 2026-12-11 · Owner: `wckdboy/gwydion` repository owner

## Context and constraints

Phase 2 (GWYDION.md §§3, 8, 15) adds authorized, read-only home timelines from Mastodon and Bluesky.
Constraints from AGENTS.md and the spec:

- Verify current official documentation before implementing; never invent API contracts.
- Never ask for primary credentials in a custom form; use the provider's own login page.
- Minimum read scopes. No write actions (likes, follows, posting, DMs) in the MVP.
- Credentials in Keychain only, never in SQLite, logs, exports or sync.
- Account removal cancels network work and purges tokens, cursors, items, search rows and edition entries.
- No mandatory Gwydion server. No shared developer secret embedded in the binary.

Sources consulted on 2026-12-11:

- Mastodon: docs.joinmastodon.org `methods/apps`, `methods/oauth`, `methods/timelines`, `entities/Status`,
  `api/guidelines`; Mastodon source `config/initializers/doorkeeper.rb` (`force_ssl_in_redirect_uri false`,
  redirect URIs allowed except `data`/`vbscript`/`javascript` schemes; `pkce_code_challenge_methods ['S256']`).
- AT Protocol: atproto.com `specs/oauth` and `specs/permission`.

## Decision

1. **Accounts model.** A new `accounts` table (migration v2) stores provider, server, DID/account ID, handle and
   display name. It holds no secrets. Each account owns one `Source` (its home timeline) through
   `sources.account_id`. Removing an account deletes its sources in the same transaction, which cascades to
   items, attachments, cursors, item states, FTS rows and edition entries (ADR-0001). It then revokes the
   token on a best-effort basis and deletes the Keychain items.
2. **Credential storage.** The `CredentialStore` protocol lives in `GwydionCore`. The production
   `KeychainCredentialStore` lives in `GwydionStorage`. It uses `kSecClassGenericPassword`, service
   `app.gwydion.credentials`, and `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, which is needed for
   background refresh and excludes credentials from backups and device migration. Items are never
   synchronizable.
3. **Login UI.** The provider's own page opens through `ASWebAuthenticationSession` (SwiftUI
   `WebAuthenticationSession`) in an ephemeral browser session, so Safari cookies are neither read nor written.
   Redirects use the custom scheme `app.gwydion`, the reverse of the owner's `gwydion.app` domain.
4. **Mastodon.**
   - Register an app per server with `POST /api/v1/apps`: `client_name` "Gwydion",
     `redirect_uris` `["app.gwydion://oauth/mastodon"]`, `scopes` "read:statuses read:accounts",
     `website` `https://gwydion.app`.
   - Authorize with PKCE S256 and a random `state`. `force_login=true` allows several accounts on one server.
   - Exchange the code at `POST /oauth/token`, then call `GET /api/v1/accounts/verify_credentials` to get the
     identity.
   - Read `GET /api/v1/timelines/home` with `limit=40`. On first fetch, read the newest page. After that,
     page forward with `min_id` from the stored opaque cursor, bounded by the 200-item page budget. IDs are
     opaque strings; compare by length, then lexically.
   - HTTP 206 ("home feed is regenerating") maps to a transient error. HTTP 401 maps to `unauthorized`, shown
     as "sign in again".
   - `spoiler_text` and `sensitive` become a content warning. A boost keeps the original author and records
     "Boosted by …" as attribution. Server filters with action `hide` drop the status; filters with action
     `warn` become a content warning.
   - The per-server client secret is stored in Keychain alongside the token, because Mastodon only issues
     confidential clients (docs: "Treat the client_id and client_secret … as if they are passwords").
5. **Bluesky (implemented, same infrastructure).**
   - AT Protocol OAuth as a native public client. The `client_id` is `https://gwydion.app/oauth/client-metadata.json`,
     served by the static site, which keeps Gwydion serverless.
   - Metadata: `application_type: native`, `token_endpoint_auth_method: none`, `dpop_bound_access_tokens: true`,
     `grant_types: [authorization_code, refresh_token]`, `response_types: [code]`,
     `redirect_uris: ["app.gwydion:/oauth/bluesky"]`.
   - Login uses PAR, PKCE S256, and DPoP with a per-session ES256 key held in the Keychain. Server nonces are
     tracked per server.
   - Identity resolution goes handle → DID → PDS → `/.well-known/oauth-protected-resource` →
     `/.well-known/oauth-authorization-server`, and the issuer and `sub` are verified after token exchange.
   - Scope is least privilege: `atproto rpc:app.bsky.feed.getTimeline?aud=*`, instead of the broad
     `transition:generic`. Timeline requests go to the PDS with `atproto-proxy: did:web:api.bsky.app#bsky_appview`.
     This depends on server support for granular permissions and must be verified against a real account
     before release. If it is rejected, the fallback is a documented scope change, recorded in an ADR amendment.
   - Incremental sync uses `getTimeline` `since` + `startCursor` (current lexicon), bounded by the page budget.
   - Bluesky sign-in only works once `https://gwydion.app/oauth/client-metadata.json` is deployed.

## Alternatives and tradeoffs

- **Bluesky app passwords** (`com.atproto.server.createSession`): simpler, but the user types a credential
  into a Gwydion-drawn form, against GWYDION.md §8. Rejected.
- **A Gwydion-hosted OAuth proxy or confidential client**: stronger client authentication, but creates a
  mandatory server, which is forbidden without owner sign-off. Rejected.
- **Non-ephemeral web session**: logs in with existing Safari cookies, but shares cookie state across apps.
  Rejected for privacy. The tradeoff is one extra login per account.
- **Storing tokens in SQLite with file protection**: simpler, but tokens would be included in backups and
  could leak through exports. Rejected.

## Consequences and risks

- End-to-end login cannot be verified automatically. It needs a real account on a real server and
  interaction with the provider's page. Contract tests use synthetic fixtures. Device login stays
  **unverified** until it has been run by hand on a device and recorded.
- Mastodon servers before 4.3 ignore PKCE parameters. The flow still works there because the client secret
  authenticates the token request.
- The privacy policy (`site/privacy/`) must describe the new data flows (server contacted, token in
  Keychain, what is fetched) before this ships.

## Verification / rollback

- `swift test`: Mastodon client and connector contract tests (registration, token, credentials, timeline
  mapping, pagination cursor, 206/401 mapping), migration v2, and account-removal cascade.
- `eng verify --profile full`.
- Manual checklist (unverified until run): log in on a device to a Mastodon server, refresh, remove the
  account, and confirm the Keychain items are gone.
- Rollback: migration v2 only adds a table and a nullable column. Reverting the code leaves them unused.

## References and supersedes

- GWYDION.md §§3, 8, 12, 15. ADR-0001. Supersedes: none.
