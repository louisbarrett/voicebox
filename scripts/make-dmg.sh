#!/usr/bin/env bash
# Build a distributable .dmg for voicebox from the existing voicebox.app.
#
# Usage:
#   ./scripts/make-dmg.sh                 # auto-detect version from Info.plist
#   VERSION=0.2.0 ./scripts/make-dmg.sh   # override version string
#   APP_BUNDLE=/path/to/voicebox.app ./scripts/make-dmg.sh
#
# Produces:
#   build/voicebox-<version>.dmg
#
# Depends only on the system-provided `hdiutil`, `sips`, `iconutil`, and
# `PlistBuddy` so it runs identically on a developer laptop and on a stock
# `macos-latest` GitHub Actions runner.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="voicebox"
APP_BUNDLE="${APP_BUNDLE:-$ROOT_DIR/$APP_NAME.app}"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/build}"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "error: $APP_BUNDLE does not exist. Run 'make' (or scripts/build-app.sh) first." >&2
    exit 1
fi

# Resolve version from the bundle so the dmg name always matches what the app
# actually reports, regardless of how it was built.
INFO_PLIST="$APP_BUNDLE/Contents/Info.plist"
if [[ -z "${VERSION:-}" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST" 2>/dev/null || echo "0.0.0")"
fi

VOLNAME="${VOLNAME:-$APP_NAME $VERSION}"
DMG_BASENAME="${DMG_BASENAME:-$APP_NAME-$VERSION}"
FINAL_DMG="$OUT_DIR/$DMG_BASENAME.dmg"

mkdir -p "$OUT_DIR"
rm -f "$FINAL_DMG"

# Build a clean staging tree so we control exactly what the user sees in Finder.
# A symlink to /Applications is the standard macOS drag-to-install affordance.
STAGING_DIR="$(mktemp -d -t voicebox-dmg-staging)"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "==> Staging $APP_BUNDLE -> $STAGING_DIR"
# Use ditto instead of cp -R so extended attributes and code signatures are
# preserved exactly. `cp -R` on macOS has historically been unreliable for
# signed bundles.
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

# Pick a volume icon (AppIcon.icns from inside the bundle) so the mounted
# volume shows the speaking-head glyph instead of the generic external-drive
# icon.
VOL_ICON_SRC="$APP_BUNDLE/Contents/Resources/AppIcon.icns"
if [[ -f "$VOL_ICON_SRC" ]]; then
    cp "$VOL_ICON_SRC" "$STAGING_DIR/.VolumeIcon.icns"
fi

echo "==> Creating $FINAL_DMG (volume: $VOLNAME)"
# UDZO = compressed read-only. This is the format people expect from a macOS
# download. -fsargs "-c c=64,a=16,e=16" tunes the HFS+ allocation to squeeze
# the compressed size a little further for small payloads.
hdiutil create \
    -volname "$VOLNAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    "$FINAL_DMG" >/dev/null

# Re-sign the DMG itself if a signing identity is available. This isn't
# required for Gatekeeper to open it, but it makes the download look less
# suspicious to users who inspect it and is a prerequisite for notarization.
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    for candidate in "Developer ID Application" "Apple Development"; do
        if security find-identity -v -p codesigning 2>/dev/null | grep -q "$candidate"; then
            SIGN_IDENTITY="$candidate"
            break
        fi
    done
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "==> Signing DMG with: $SIGN_IDENTITY"
    codesign --force --sign "$SIGN_IDENTITY" "$FINAL_DMG" || \
        echo "    warning: DMG signing failed; the unsigned image is still valid."
fi

SIZE_HUMAN="$(du -h "$FINAL_DMG" | awk '{print $1}')"
echo
echo "==> Built: $FINAL_DMG ($SIZE_HUMAN)"
echo
echo "Verify with:"
echo "  hdiutil verify \"$FINAL_DMG\""
echo "  spctl -a -vvv -t open --context context:primary-signature \"$FINAL_DMG\" || true"
