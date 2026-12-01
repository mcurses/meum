#!/bin/sh
# Builds the meum app and assembles build/meum.app:
#   Contents/MacOS/meum                 the app (App/ SwiftPM package, links GhosttyKit statically)
#   Contents/Info.plist                bundle id io.github.mcurses.meum
#   Contents/Resources/ghostty         Ghostty's resources (shell-integration, themes) = GHOSTTY_RESOURCES_DIR
#   Contents/Resources/terminfo        compiled terminfo, the SIBLING of ghostty/ (libghostty derives TERMINFO
#                                      as dirname(GHOSTTY_RESOURCES_DIR)/terminfo at spawn)
#   Contents/Resources/bin/zmx         the bundled zmx
#   Contents/Resources/bin/meum         the `meum` CLI (root package); bin/ is prepended to PATH in every tab
#   Contents/Resources/bin/meum-hook    the Claude Code hook forwarder (Resources/bin/meum-hook)
#   Contents/Resources/Assets.car       the app icon, compiled by actool from Resources/icon/meum.icon
#   Contents/Resources/meum.icns        its flattened fallback for macOS before 26
#   Contents/Frameworks/libMeumKit.dylib the widget interface, shared with every widget library at run time
# Run scripts/setup.sh first (it short-circuits when vendor/ is ready).
#
# Usage: scripts/build-app.sh [debug|release]   (default release)
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP="$ROOT/build/meum.app"
GHOSTTY="$ROOT/vendor/ghostty"
ZMX="$ROOT/vendor/zmx/zig-out/bin/zmx"

[ -f "$GHOSTTY/macos/GhosttyKit.xcframework/macos-arm64/libghostty-internal.a" ] || {
  echo "build-app: GhosttyKit missing; run scripts/setup.sh" >&2; exit 1; }
[ -x "$ZMX" ] || { echo "build-app: zmx missing; run scripts/setup.sh" >&2; exit 1; }
# zmx's wire protocol must be the one recorded in scripts/zmx-protocol (why: see that file)
ZMX_PROTO="$(sed -n 's/^pub const PROTOCOL_VERSION: u8 = \([0-9]*\);.*/\1/p' "$ROOT/vendor/zmx/src/ipc.zig")"
ZMX_RECORDED="$(grep -v '^#' "$ROOT/scripts/zmx-protocol" | tr -d ' \n')"
[ -n "$ZMX_PROTO" ] || { echo "build-app: can't read PROTOCOL_VERSION from vendor/zmx/src/ipc.zig" >&2; exit 1; }
if [ "$ZMX_PROTO" != "$ZMX_RECORDED" ] && [ "${MEUM_ZMX_PROTOCOL_CHANGE:-}" != 1 ]; then
  echo "build-app: vendor/zmx speaks wire protocol $ZMX_PROTO, scripts/zmx-protocol records $ZMX_RECORDED." >&2
  echo "build-app: installing this meum would cut it off from every running session; read scripts/zmx-protocol" >&2
  echo "build-app: (MEUM_ZMX_PROTOCOL_CHANGE=1 builds anyway, for an isolated test instance)" >&2
  exit 1
fi

echo "build-app: swift build -c $CONFIG (App/)"
(cd "$ROOT/App" && swift build -c "$CONFIG" --product MeumApp)
BIN="$(cd "$ROOT/App" && swift build -c "$CONFIG" --product MeumApp --show-bin-path)/MeumApp"
echo "build-app: swift build -c $CONFIG --product meum (CLI)"
(cd "$ROOT" && swift build -c "$CONFIG" --product meum)
CLI="$(cd "$ROOT" && swift build -c "$CONFIG" --product meum --show-bin-path)/meum"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/meum"
cp "$(dirname "$BIN")/libMeumKit.dylib" "$APP/Contents/Frameworks/libMeumKit.dylib"
# the build's rpaths point into .build; the bundle finds MeumKit next to itself
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/meum" 2>/dev/null || true
cp "$ZMX" "$APP/Contents/Resources/bin/zmx"
cp "$CLI" "$APP/Contents/Resources/bin/meum"
# the icon in its four macOS appearances (Assets.car) plus a flattened meum.icns fallback, 16-1024 px
xcrun actool "$ROOT/Resources/icon/meum.icon" --compile "$APP/Contents/Resources" \
  --platform macosx --minimum-deployment-target 14.0 --app-icon meum --standalone-icon-behavior all \
  --output-partial-info-plist "$ROOT/build/icon-partial-Info.plist" >/dev/null
cp "$ROOT/Resources/bin/meum-hook" "$APP/Contents/Resources/bin/meum-hook"
chmod 755 "$APP/Contents/Resources/bin/meum-hook"
# Ghostty's resources without the docs; terminfo as the sibling directory
mkdir -p "$APP/Contents/Resources/ghostty"
cp -R "$GHOSTTY/zig-out/share/ghostty/shell-integration" "$APP/Contents/Resources/ghostty/"
cp -R "$GHOSTTY/zig-out/share/ghostty/themes" "$APP/Contents/Resources/ghostty/"
cp -R "$GHOSTTY/zig-out/share/terminfo" "$APP/Contents/Resources/terminfo"

VERSION="${MEUM_VERSION:-$(cat "$ROOT/VERSION")}"   # VERSION: the release being prepared (local builds say so too)
BUILD="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo dev)"
# The meum:// link scheme (meum://focus?claude=ID) only in builds that get installed (install-local.sh, release.sh set
# MEUM_URL_SCHEME=1): a development or test build in build/ would otherwise be one more handler macOS might pick.
URL_TYPES=""
if [ "${MEUM_URL_SCHEME:-0}" = 1 ]; then
  URL_TYPES='  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>io.github.mcurses.meum</string>
    <key>CFBundleURLSchemes</key><array><string>meum</string></array>
  </dict></array>'
fi
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.mcurses.meum</string>
  <key>CFBundleName</key><string>meum</string>
  <key>CFBundleDisplayName</key><string>meum</string>
  <key>CFBundleExecutable</key><string>meum</string>
  <key>CFBundleIconFile</key><string>meum</string>
  <key>CFBundleIconName</key><string>meum</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
$URL_TYPES</dict>
</plist>
EOF

# Signing. An ad-hoc signature has no identity, so macOS pins privacy grants (screen recording,
# accessibility) to the binary's hash and drops them on every rebuild. A stable certificate makes the
# designated requirement `identifier "io.github.mcurses.meum" and certificate leaf = H"…"`, which
# survives rebuilds. Default: the maintainer's local self-signed certificate; MEUM_SIGN_IDENTITY overrides it
# (later a "Developer ID Application: …" identity for builds shared with others). Falls back to ad-hoc
# when the identity is missing.
SIGN_IDENTITY="${MEUM_SIGN_IDENTITY:-Max Studanski Local Code Signing}"
if [ "$SIGN_IDENTITY" != "-" ] && ! security find-identity -p codesigning | grep -q "\"$SIGN_IDENTITY\""; then
  echo "build-app: signing identity \"$SIGN_IDENTITY\" not found; signing ad-hoc (privacy grants won't survive rebuilds)" >&2
  SIGN_IDENTITY="-"
fi
sign() { codesign --force --sign "$SIGN_IDENTITY" "$@"; }
sign "$APP/Contents/Resources/bin/zmx"
sign "$APP/Contents/Resources/bin/meum"
sign "$APP/Contents/Frameworks/libMeumKit.dylib"
sign --identifier io.github.mcurses.meum "$APP"
codesign --verify --strict "$APP"
echo "build-app: signed with \"$SIGN_IDENTITY\""
echo "build-app: $APP"
