#!/usr/bin/env bash
# Build, sign, export and validate a Gwydion App Store build; upload it to TestFlight with --upload.
# Process, one-time setup and the Keychain items this reads: docs/release.md.
#
#   scripts/release.sh            archive + export + validate (no upload)
#   scripts/release.sh --upload   same, then upload to App Store Connect (clean tree at origin/main only)
#
# Build numbers: CFBundleVersion is the UTC time as YYYYMMDD.HHMM, so every build is higher than
# the last without a counter to keep in the repo. MARKETING_VERSION comes from project.yml.
set -euo pipefail

UPLOAD=0
for arg in "$@"; do
  case "$arg" in
    --upload) UPLOAD=1 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "release: unknown argument: $arg" >&2; exit 2 ;;
  esac
done

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

ASC_SERVICE=app.gwydion.asc
SIGNING_KEYCHAIN="$HOME/Library/Keychains/gwydion-signing.keychain-db"
SIGNING_KEYCHAIN_SERVICE=app.gwydion.signing-keychain
PROFILE_NAME="Gwydion App Store"
BUNDLE_ID=app.gwydion.Gwydion

die() { echo "release: $*" >&2; exit 1; }
kc() { security find-generic-password -s "$1" -a "$2" -w 2>/dev/null || die "missing Keychain item $1/$2 (docs/release.md)"; }

[[ "$(uname)" == Darwin ]] || die "macOS only"
command -v xcodegen >/dev/null || die "xcodegen not installed"

if (( UPLOAD )); then
  git fetch --quiet origin main
  [[ -z "$(git status --porcelain)" ]] || die "--upload needs a clean working tree"
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "--upload needs HEAD == origin/main"
fi

TEAM_ID=$(kc "$ASC_SERVICE" team_id)
KEY_ID=$(kc "$ASC_SERVICE" key_id)
ISSUER_ID=$(kc "$ASC_SERVICE" issuer_id)

# The distribution key lives in a dedicated keychain so codesign never waits on a GUI prompt.
[[ -f "$SIGNING_KEYCHAIN" ]] || die "signing keychain not found: $SIGNING_KEYCHAIN"
printf 'unlock-keychain -p %s %s\n' "$(kc "$SIGNING_KEYCHAIN_SERVICE" password)" "$SIGNING_KEYCHAIN" | security -i >/dev/null
security find-identity -v -p codesigning "$SIGNING_KEYCHAIN" | grep -q "Apple Distribution" \
  || die "no valid Apple Distribution identity in $SIGNING_KEYCHAIN"

cat > Config/Signing.local.xcconfig <<EOF
// Written by scripts/release.sh. Machine-local; git-ignored. Release configuration only.
DEVELOPMENT_TEAM[config=Release] = $TEAM_ID
CODE_SIGN_STYLE[config=Release] = Manual
GWYDION_CODE_SIGN_IDENTITY[config=Release] = Apple Distribution
PROVISIONING_PROFILE_SPECIFIER[config=Release] = $PROFILE_NAME
OTHER_CODE_SIGN_FLAGS[config=Release] = \$(inherited) --keychain $SIGNING_KEYCHAIN
EOF

BUILD=$(date -u +%Y%m%d.%H%M)
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' project.yml | head -1)
OUT="$ROOT/build/release/$VERSION-$BUILD"
[[ ! -e "$OUT" ]] || die "$OUT already exists; wait a minute so the build number moves on"
mkdir -p "$OUT"

# The App Store Connect key exists on disk only inside this 0700 directory, only for this run.
KEY_DIR=$(mktemp -d "${TMPDIR:-/tmp}/gwydion-asc.XXXXXX")
chmod 700 "$KEY_DIR"
cleanup() { rm -P "$KEY_DIR"/*.p8 2>/dev/null || true; rm -rf "$KEY_DIR"; }
trap cleanup EXIT
( umask 077; kc "$ASC_SERVICE" p8_base64 | base64 -D > "$KEY_DIR/AuthKey_$KEY_ID.p8" )

echo "release: Gwydion $VERSION ($BUILD) from $(git rev-parse --short HEAD)$( [[ -n "$(git status --porcelain)" ]] && echo ' + uncommitted changes')"

xcodegen generate --quiet
xcodebuild archive -project Gwydion.xcodeproj -scheme Gwydion -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/Gwydion.xcarchive" \
  CURRENT_PROJECT_VERSION="$BUILD" > "$OUT/archive.log" 2>&1 \
  || { tail -30 "$OUT/archive.log" >&2; die "archive failed (log: $OUT/archive.log)"; }

APP="$OUT/Gwydion.xcarchive/Products/Applications/Gwydion.app"
codesign --verify --deep --strict "$APP" || die "archived app fails signature verification"
SIGNATURE=$(codesign -dvv "$APP" 2>&1)
[[ "$SIGNATURE" == *$'\n'"Authority=Apple Distribution"* ]] || die "archive is not signed for distribution"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")" == "$BUILD" ]] || die "build number not applied"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")" == "$BUNDLE_ID" ]] || die "unexpected bundle identifier"
ENTITLEMENTS=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)
[[ "$ENTITLEMENTS" == *"<key>get-task-allow</key><true/>"* ]] && die "archive allows debugging (get-task-allow)"

cp scripts/ExportOptions.plist "$OUT/ExportOptions.plist"
plutil -replace teamID -string "$TEAM_ID" "$OUT/ExportOptions.plist"
plutil -replace provisioningProfiles -json "{\"$BUNDLE_ID\":\"$PROFILE_NAME\"}" "$OUT/ExportOptions.plist"
xcodebuild -exportArchive -archivePath "$OUT/Gwydion.xcarchive" -exportPath "$OUT/export" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" > "$OUT/export.log" 2>&1 \
  || { tail -30 "$OUT/export.log" >&2; die "export failed (log: $OUT/export.log)"; }
IPA="$OUT/export/Gwydion.ipa"

altool() { API_PRIVATE_KEYS_DIR="$KEY_DIR" xcrun altool "$@" -t ios --apiKey "$KEY_ID" --apiIssuer "$ISSUER_ID"; }

altool --validate-app -f "$IPA" > "$OUT/validate.log" 2>&1 \
  || { tail -30 "$OUT/validate.log" >&2; die "validation failed (log: $OUT/validate.log)"; }
echo "release: validated $IPA"

if (( UPLOAD )); then
  altool --upload-app -f "$IPA" > "$OUT/upload.log" 2>&1 \
    || { tail -30 "$OUT/upload.log" >&2; die "upload failed (log: $OUT/upload.log)"; }
  grep -E "UPLOAD SUCCEEDED|Delivery UUID" "$OUT/upload.log" || true
  echo "release: uploaded Gwydion $VERSION ($BUILD); TestFlight processing usually takes 5-30 minutes"
  # Record the upload: an annotated tag on the uploaded commit and a GitHub prerelease with generated notes since
  # the previous build's tag. Best effort: a failure here never undoes the upload.
  TAG="v$VERSION-build.$BUILD"
  PREVIOUS=$(git tag --list 'v*-build.*' --sort=-version:refname | head -1)
  if git tag -a "$TAG" -m "Gwydion $VERSION ($BUILD), TestFlight" && git push -q origin "$TAG"; then
    NOTES_FROM=()
    [[ -n "$PREVIOUS" ]] && NOTES_FROM=(--notes-start-tag "$PREVIOUS")
    gh release create "$TAG" --prerelease --verify-tag --generate-notes ${NOTES_FROM[@]+"${NOTES_FROM[@]}"} \
      --title "Gwydion $VERSION ($BUILD) — TestFlight" > /dev/null \
      && echo "release: tagged $TAG and published a GitHub prerelease" \
      || echo "release: tagged $TAG; GitHub release not created (run: gh release create $TAG --prerelease --generate-notes)"
  else
    echo "release: could not tag $TAG (upload succeeded)"
  fi
else
  echo "release: not uploaded (run with --upload from a clean origin/main to upload)"
fi
