#!/usr/bin/env bash
# Builds dist/Nimbo FTP.app (arm64, ad-hoc signed). Usage: Scripts/bundle.sh [--zip]
#
# The repo lives under ~/Documents (File Provider synced), which adds xattrs/detritus that make codesign fail.
# So the bundle is assembled and signed in a staging dir under ~/Library/Caches/Nimbo-build/ and only then
# copied to dist/ with ditto --norsrc.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MAKE_ZIP=0
[[ "${1:-}" == "--zip" ]] && MAKE_ZIP=1

STAGE_ROOT="$HOME/Library/Caches/Nimbo-build/bundle-stage"
STAGE_APP="$STAGE_ROOT/Nimbo FTP.app"
DIST="$ROOT/dist"

echo "==> swift build -c release (arm64)"
swift build -c release --arch arm64 --product Nimbo
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
BIN="$BIN_DIR/Nimbo"
[[ -x "$BIN" ]] || { echo "error: binary not found at $BIN" >&2; exit 1; }

VERSION="$(tr -d '[:space:]' < VERSION)"
if BUILD_NUM="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null)" && [[ -n "$BUILD_NUM" ]]; then :; else BUILD_NUM="$(date +%Y%m%d%H%M)"; fi

echo "==> assembling $STAGE_APP (version $VERSION build $BUILD_NUM)"
rm -rf "$STAGE_ROOT"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
ditto --norsrc --noextattr "$BIN" "$STAGE_APP/Contents/MacOS/Nimbo"
for b in Nimbo_NimboApp.bundle Nimbo_NimboCore.bundle; do
    [[ -d "$BIN_DIR/$b" ]] || { echo "error: missing resource bundle $b in $BIN_DIR" >&2; exit 1; }
    ditto --norsrc --noextattr "$BIN_DIR/$b" "$STAGE_APP/Contents/Resources/$b"
done
ditto --norsrc --noextattr Packaging/AppIcon.icns "$STAGE_APP/Contents/Resources/AppIcon.icns"
ditto --norsrc --noextattr Packaging/Licenses "$STAGE_APP/Contents/Resources/Licenses"

PLIST="$STAGE_APP/Contents/Info.plist"
cp Packaging/Info.plist "$PLIST"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$BUILD_NUM" "$PLIST"
plutil -lint "$PLIST" >/dev/null

echo "==> self-containment check (otool -L)"
BAD="$(otool -L "$STAGE_APP/Contents/MacOS/Nimbo" | tail -n +2 | awk '{print $1}' \
      | grep -E '^(/opt/homebrew|/usr/local|@rpath)' || true)"
if [[ -n "$BAD" ]]; then
    echo "error: binary links against non-system libraries:" >&2
    echo "$BAD" >&2
    exit 1
fi
echo "    ok: no /opt/homebrew, /usr/local or @rpath dependencies"

echo "==> codesign (ad-hoc)"
xattr -cr "$STAGE_APP" || true
find "$STAGE_APP" -name '.DS_Store' -delete
codesign --force --deep --options runtime --timestamp=none --sign - "$STAGE_APP"
codesign --verify --deep --strict --verbose=2 "$STAGE_APP"

echo "==> copying to dist/"
mkdir -p "$DIST"
rm -rf "$DIST/Nimbo FTP.app"
ditto --norsrc "$STAGE_APP" "$DIST/Nimbo FTP.app"
xattr -cr "$DIST/Nimbo FTP.app" 2>/dev/null || true
# File Provider may re-add com.apple.FinderInfo to the dist copy asynchronously, which makes a later
# `codesign --verify` on it fail even though the signature is fine. The staged copy (and the zip) stay pristine.
if codesign --verify --deep --strict "$DIST/Nimbo FTP.app" 2>/dev/null; then
    echo "    dist copy verifies"
else
    echo "    note: dist copy was decorated by File Provider; verify the staged copy or the zip instead:"
    echo "          codesign --verify --deep --strict --verbose=2 \"$STAGE_APP\""
fi

if [[ $MAKE_ZIP -eq 1 ]]; then
    ZIP="$DIST/Nimbo-FTP-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent --norsrc "$STAGE_APP" "$ZIP"
    echo "==> $ZIP"
fi

echo "==> done: $DIST/Nimbo FTP.app  (signed copy: $STAGE_APP)"
echo "    Ad-hoc signed: on another Mac use right-click > Open or 'xattr -dr com.apple.quarantine \"Nimbo FTP.app\"'."
