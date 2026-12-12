# Releasing Gwydion to TestFlight

Releases are built, signed and uploaded locally on the owner's Mac (owner decision, 2026-12-12). CI never holds
signing material. Every upload needs the owner's explicit go-ahead (AGENTS.md: Security constraints).

## Version and build numbers

- **Version** (`CFBundleShortVersionString`): `MARKETING_VERSION` in `project.yml`, changed by hand in a reviewed
  commit when the user-facing version changes.
- **Build** (`CFBundleVersion`): the UTC time of the release as `YYYYMMDD.HHMM`, for example `20261212.1405`.
  `scripts/release.sh` sets it at archive time. It always increases, it needs no counter in the repo, and the build
  number on its own says when it was made. App Store Connect compares builds component by component, so these all
  sort above the first upload, `1`.
- Local and simulator builds keep `CURRENT_PROJECT_VERSION: "1"` from `project.yml`.

## Release blockers

- **Web spaces (ADR-0006, issue #43).** Internal TestFlight builds may include the experimental Web spaces switch
  (off by default), so the owner can run the physical-device checklist. Before any App Store submission, every item
  of the checklist in [ADR-0006](adr/0006-web-spaces.md) must pass on a real iPhone and iPad, and ADR-0006 must be
  Accepted. Otherwise remove the feature, or ship external links only, before submitting.

## Release steps

1. Merge to `main` and pass `./.agents/bin/eng verify --profile full` on that commit.
2. Dry run, which archives, exports and validates with Apple but does not upload:
   `scripts/release.sh`
3. Once the owner approves the upload: `scripts/release.sh --upload`. This needs a clean tree at
   `origin/main`.
4. Output, logs and the IPA go to the git-ignored `build/release/<version>-<build>/`. After a successful upload
   the script tags the commit `v<version>-build.<build>`, pushes the tag and publishes a GitHub prerelease with
   notes generated since the previous build's tag (best effort; it never undoes an upload).
5. After processing (5–30 minutes) the build appears in App Store Connect → Gwydion → TestFlight for the
   **Internal** group. External testing needs test information and Beta App Review.

## Signing setup

`project.yml` attaches `Config/Gwydion.xcconfig` to the app target only.
By default that means automatic signing with no team, which is all simulator builds and tests need.
`scripts/release.sh` writes the git-ignored `Config/Signing.local.xcconfig`, which overrides only the
**Release** configuration with manual distribution signing. Signing is set on the app target only, because Swift
package targets reject a provisioning profile.

The script reads these items from the login Keychain. None of them are in the repo.

| Keychain service | Account | Contents |
| --- | --- | --- |
| `app.gwydion.asc` | `team_id`, `key_id`, `issuer_id` | App Store Connect API team key identifiers |
| `app.gwydion.asc` | `p8_base64` | The API key's `.p8` PEM, base64-encoded |
| `app.gwydion.signing-keychain` | `password` | Random password of the signing keychain |

- The Apple Distribution certificate and its private key live in their own keychain,
  `~/Library/Keychains/gwydion-signing.keychain-db`. That keychain is in the user search list, and its partition
  list allows Apple tools, so `codesign` never waits on a GUI prompt.
- The App Store provisioning profile is named **Gwydion App Store** (type `IOS_APP_STORE`, bundle ID
  `app.gwydion.Gwydion`).
- During a run, the `.p8` exists on disk only in a `0700` temporary directory. It is removed on exit.

### One-time setup on a new Mac, or after expiry

The certificate and profile expire on 2027-12-11. To renew them:

1. Create an App Store Connect **team** API key with the App Manager role (Users and Access → Integrations →
   App Store Connect API). Store its values under `app.gwydion.asc` as listed above.
2. Create a keychain with a random password and store that password under `app.gwydion.signing-keychain`. Then:
   - Generate an RSA 2048 key and a CSR.
   - Create a `DISTRIBUTION` certificate with the API (`POST /v1/certificates`).
   - Import the key and certificate into the keychain. Also import Apple's WWDR G3 intermediate
     (`https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer`).
   - Run `security set-key-partition-list -S apple-tool:,apple:,codesign: -s`.
3. Add the keychain to the user search list. Pass every keychain path as its own argument.
4. Create an `IOS_APP_STORE` profile named "Gwydion App Store" for the certificate with the API, and save it to
   `~/Library/Developer/Xcode/UserData/Provisioning Profiles/<uuid>.mobileprovision`.

Do not sign releases with an Apple Development identity stored in another tool's keychain. If that keychain is
locked, `codesign` waits on an invisible dialog and then fails with `errSecInternalComponent`.

## Rollback

TestFlight builds can be expired in App Store Connect (TestFlight → build → Expire Build). A bad build is never
deleted. Ship a fixed build with a later build number instead.
