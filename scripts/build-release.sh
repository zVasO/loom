#!/usr/bin/env bash
#
# Builds dist/Loom.app and dist/Loom-<version>.dmg, ready to double-click:
# Release build, bundle assembly, Developer ID signature (Hardened Runtime,
# ADR-0004), DMG with an Applications shortcut, notarisation and staple.
# Non-interactive: what the release wizard runs on your Mac and what
# .github/workflows/release.yml runs on a tag.
#
# Built with xcodebuild, not `swift build`: the resource accessor SwiftPM's own
# build generates looks for the resource bundles at the .app's root, where a
# signed app cannot hold anything — the packaged app would stop on its first
# `Bundle.module` (ours and Highlightr's). Xcode's accessor looks in
# Contents/Resources first.
#
# Environment:
#   LOOM_BUNDLE_ID       required — e.g. com.example.loom
#   LOOM_SIGN_IDENTITY   "Developer ID Application: Name (TEAMID)"; "-" (the
#                        default) signs ad hoc: the app runs, but Gatekeeper
#                        warns on first launch and nothing is notarised.
#   LOOM_VERSION         CFBundleShortVersionString; default: latest v* tag, or 0.0.0
#   LOOM_BUILD_NUMBER    CFBundleVersion; default: the commit count
#   LOOM_ARCHS           default "arm64 x86_64" (universal)
#   Notarisation — one of the two, otherwise skipped:
#     LOOM_NOTARY_PROFILE   a `xcrun notarytool store-credentials` keychain profile
#     APPLE_API_KEY_PATH + APPLE_API_KEY_ID + APPLE_API_ISSUER_ID
#                           an App Store Connect API key (.p8), what CI uses
set -euo pipefail
cd "$(dirname "$0")/.."

: "${LOOM_BUNDLE_ID:?set LOOM_BUNDLE_ID (e.g. com.example.loom)}"
IDENTITY="${LOOM_SIGN_IDENTITY:--}"
ARCHS="${LOOM_ARCHS:-arm64 x86_64}"
if [[ -z "${LOOM_VERSION:-}" ]]; then
  LOOM_VERSION=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || echo v0.0.0)
fi
VERSION="${LOOM_VERSION#v}"
BUILD_NUMBER="${LOOM_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "error: version '$VERSION' is not N, N.N or N.N.N (macOS refuses it)" >&2
  exit 1
fi

DERIVED=.build/xcode
PRODUCTS="$DERIVED/Build/Products/Release"
APP=dist/Loom.app
DMG="dist/Loom-$VERSION.dmg"

log() { printf '\n▸ %s\n' "$1"; }

# ── Build ──────────────────────────────────────────────────────────────────
log "Release build ($ARCHS)"
# Skip validation: xcodebuild otherwise asks, in Xcode, to trust each package
# plug-in (SwiftTerm's build-info one) and refuses to build headless.
for scheme in LoomApp loom loom-hook; do
  xcodebuild build -quiet \
    -scheme "$scheme" -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED" \
    -skipPackagePluginValidation -skipMacroValidation \
    ARCHS="$ARCHS" ONLY_ACTIVE_ARCH=NO
done

# ── Bundle ─────────────────────────────────────────────────────────────────
log "Assembling $APP ($VERSION, build $BUILD_NUMBER)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The app's executable keeps its product name: `Loom` would be the same file
# as the `loom` CLI on a case-insensitive disk (the default on macOS), and the
# CLI, copied second, would replace the app. The CLI and the hook stay beside
# it, where AppModel.companionBinaryURL looks for them.
cp "$PRODUCTS/LoomApp" "$APP/Contents/MacOS/LoomApp"
cp "$PRODUCTS/loom" "$APP/Contents/MacOS/loom"
cp "$PRODUCTS/loom-hook" "$APP/Contents/MacOS/loom-hook"
[[ $(ls "$APP/Contents/MacOS" | wc -l) -eq 3 ]] || { echo "error: Contents/MacOS should hold 3 binaries" >&2; exit 1; }
cp Assets/loom.icns "$APP/Contents/Resources/loom.icns"
# Every resource bundle: ours (logo, workflow editor) and the dependencies'
# (Highlightr's highlight.js and themes, GRDB's privacy manifest…).
shopt -s nullglob
bundles=("$PRODUCTS"/*.bundle)
shopt -u nullglob
if (( ${#bundles[@]} == 0 )); then
  echo "error: no resource bundle in $PRODUCTS" >&2
  exit 1
fi
for b in "${bundles[@]}"; do
  ditto "$b" "$APP/Contents/Resources/$(basename "$b")"
  echo "  + $(basename "$b")"
done
[[ -d "$APP/Contents/Resources/Loom_LoomApp.bundle" ]] || { echo "error: Loom_LoomApp.bundle missing" >&2; exit 1; }

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>LoomApp</string>
  <key>CFBundleIconFile</key><string>loom</string>
  <key>CFBundleIdentifier</key><string>${LOOM_BUNDLE_ID}</string>
  <key>CFBundleName</key><string>Loom</string>
  <key>CFBundleDisplayName</key><string>Loom</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
  </dict>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# ── Signature ──────────────────────────────────────────────────────────────
ENTITLEMENTS=scripts/release/Loom.entitlements
if [[ "$IDENTITY" == "-" ]]; then
  log "Ad hoc signature (no Developer ID: Gatekeeper will warn)"
  sign() { codesign --force --sign - --options runtime "$@"; }
else
  log "Signing with $IDENTITY (Hardened Runtime)"
  sign() { codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@"; }
fi
# Inside out: the helpers first, the app last (it seals what it contains).
sign "$APP/Contents/MacOS/loom-hook"
sign "$APP/Contents/MacOS/loom"
sign --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --strict --verbose=2 "$APP"

# ── DMG ────────────────────────────────────────────────────────────────────
log "Disk image $DMG"
STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP" "$STAGING/Loom.app"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Loom" -srcfolder "$STAGING" -ov -format UDZO "$DMG"
[[ "$IDENTITY" == "-" ]] || codesign --force --sign "$IDENTITY" --timestamp "$DMG"

# ── Notarisation ───────────────────────────────────────────────────────────
notary_auth=()
if [[ -n "${LOOM_NOTARY_PROFILE:-}" ]]; then
  notary_auth=(--keychain-profile "$LOOM_NOTARY_PROFILE")
elif [[ -n "${APPLE_API_KEY_PATH:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER_ID:-}" ]]; then
  notary_auth=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")
fi
if [[ "$IDENTITY" == "-" ]]; then
  log "Notarisation skipped (ad hoc signature)"
elif (( ${#notary_auth[@]} == 0 )); then
  log "Notarisation skipped (no LOOM_NOTARY_PROFILE nor App Store Connect API key)"
else
  log "Notarisation (a few minutes)"
  # The DMG, not a zip of the app: Apple notarises what it contains too, and
  # the ticket stapled to the DMG lets Gatekeeper accept it offline.
  xcrun notarytool submit "$DMG" "${notary_auth[@]}" --wait --timeout 30m | tee "$STAGING/notary.log"
  if ! grep -q "status: Accepted" "$STAGING/notary.log"; then
    id=$(awk '/^  id:/ {print $2; exit}' "$STAGING/notary.log")
    [[ -n "$id" ]] && xcrun notarytool log "$id" "${notary_auth[@]}" || true
    echo "error: notarisation refused" >&2
    exit 1
  fi
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
fi

log "Done: $DMG"
echo "dmg=$DMG" >> "${GITHUB_OUTPUT:-/dev/null}"
echo "version=$VERSION" >> "${GITHUB_OUTPUT:-/dev/null}"
