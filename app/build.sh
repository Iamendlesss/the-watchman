#!/bin/bash
# Builds "The Watchman.app", the menu bar app that starts, stops and shows the paper bot.
# Apple's command line tools are enough (no Xcode). Nothing about this Mac is written into the repository:
# the project folder and Node's location go into the built app's Info.plist only.
#
#   app/build.sh            build it (into ~/Library/Caches/TheWatchman)
#   app/build.sh --install  also put it in Applications and open it (npm run app does this)
#
# Everything is built outside the project folder, because a project in an iCloud-synced folder gets iCloud's
# file tags on every new file, and macOS refuses to sign an app that carries them.
set -euo pipefail
cd "$(dirname "$0")"
APP_DIR="$(pwd)"
ROOT="$(cd .. && pwd)"
WORK="$HOME/Library/Caches/TheWatchman"
SCRATCH="$WORK/swift-build"
mkdir -p "$WORK"

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift was not found. Install Apple's command line tools first: xcode-select --install"
  exit 1
fi
NODE_BIN="$(command -v node || true)"
if [ -z "$NODE_BIN" ]; then
  echo "Node.js was not found. Install Node 22 or newer first."
  exit 1
fi
NODE_DIR="$(dirname "$NODE_BIN")"
if [ ! -x "$NODE_DIR/npm" ]; then
  echo "npm was not found next to node in $NODE_DIR."
  exit 1
fi
VERSION="$("$NODE_BIN" -p "require('$ROOT/package.json').version")"

# Quiet unless something fails. Tried twice: with only the command line tools, a first compile now and then
# can't load a Swift macro plugin, and a second one always can.
build() {
  local log
  log="$(mktemp)"
  if ! swift build -c release --scratch-path "$SCRATCH" --product "$1" >"$log" 2>&1 &&
    ! swift build -c release --scratch-path "$SCRATCH" --product "$1" >"$log" 2>&1; then
    cat "$log"
    rm -f "$log"
    exit 1
  fi
  rm -f "$log"
}
echo "Building The Watchman $VERSION (this takes a minute the first time)..."
build Watchman
build MakeIcon
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"

OUT="$WORK/The Watchman.app"
ICONSET="$WORK/AppIcon.iconset"
rm -rf "$OUT" "$ICONSET"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources" "$ICONSET"
cp "$BIN_DIR/Watchman" "$OUT/Contents/MacOS/Watchman"

# The icon, in every size macOS asks for. A picture saved as app/icon/AppIcon.local.<ext> is used when present
# (with an optional "x y size" crop in app/icon/AppIcon.local.crop); otherwise the app draws its own eye.
PICTURE="$(ls "$APP_DIR"/icon/AppIcon.local.* 2>/dev/null | grep -v '\.crop$' | head -1 || true)"
if [ -n "$PICTURE" ]; then
  CROP=""
  [ -f "$APP_DIR/icon/AppIcon.local.crop" ] && CROP="$(cat "$APP_DIR/icon/AppIcon.local.crop")"
  # shellcheck disable=SC2086
  "$BIN_DIR/MakeIcon" "$WORK/icon-1024.png" "$PICTURE" $CROP
else
  "$BIN_DIR/MakeIcon" "$WORK/icon-1024.png"
fi
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$WORK/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z "$d" "$d" "$WORK/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/AppIcon.icns"

PLIST="$OUT/Contents/Info.plist"
cat > "$PLIST" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>The Watchman</string>
  <key>CFBundleDisplayName</key><string>The Watchman</string>
  <key>CFBundleIdentifier</key><string>app.thewatchman.menubar</string>
  <key>CFBundleExecutable</key><string>Watchman</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>0</string>
  <key>CFBundleVersion</key><string>0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
XML
# plutil writes these values safely, whatever characters the folder names contain.
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$VERSION" "$PLIST"
plutil -replace WatchmanProjectDir -string "$ROOT" "$PLIST"
plutil -replace WatchmanNodeDir -string "$NODE_DIR" "$PLIST"
plutil -lint "$PLIST" >/dev/null

# Signed for this Mac only (ad hoc). An app built here opens without a warning.
xattr -cr "$OUT"
codesign --force --sign - --identifier app.thewatchman.menubar "$OUT" 2>/dev/null || { echo "Signing the app failed."; exit 1; }
codesign --verify --strict "$OUT"
echo "Built: $OUT"

if [ "${1:-}" = "--install" ]; then
  if [ -w /Applications ]; then DEST=/Applications; else DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
  # Close a running copy so the new one opens. The bot runs in its own process group and keeps going. (A signal,
  # not a Quit, so the "bot is running" question doesn't hold the install up.)
  RUNNING="$DEST/The Watchman.app/Contents/MacOS/Watchman"
  pkill -f "$RUNNING" 2>/dev/null || true
  for _ in $(seq 1 40); do pgrep -f "$RUNNING" >/dev/null 2>&1 || break; sleep 0.25; done
  if pgrep -f "$RUNNING" >/dev/null 2>&1; then
    echo "The Watchman is still open. Quit it and run this again."
    exit 1
  fi
  rm -rf "$DEST/The Watchman.app"
  cp -R "$OUT" "$DEST/"
  echo "Installed: $DEST/The Watchman.app"
  open "$DEST/The Watchman.app"
  echo "The Watchman is open. Find it later in Applications, Launchpad or Spotlight, like any other app."
fi
