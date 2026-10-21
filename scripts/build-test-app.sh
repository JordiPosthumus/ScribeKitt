#!/bin/bash
# Build a separately-identified ScribeKitt test bundle.
#
# The installed /Applications/ScribeKitt.app is never touched: this bundle uses
# its own bundle identifier, preferences, TCC identity, and (via the
# ScribeKittModelRoot default) its own optional Bark model folder.
#
# Usage:
#   scripts/build-test-app.sh
#   TEST_BUNDLE_ID=com.example.test TEST_APP_NAME=MyTest.app scripts/build-test-app.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/.."

APP_NAME="${TEST_APP_NAME:-ScribeKitt-BarkTest.app}"
BUNDLE_ID="${TEST_BUNDLE_ID:-com.audiowhisper.barktest}"
DISPLAY_NAME="${TEST_DISPLAY_NAME:-ScribeKitt Bark Test}"
EXECUTABLE="AudioWhisper"
VERSION="$(cat VERSION | tr -d '[:space:]')"
BUILD_NUMBER="${VERSION//./}"

echo "Building $DISPLAY_NAME ($BUNDLE_ID), version $VERSION"

# Optional extra SwiftPM flags (used by sandboxed CI/dev shells).
SWIFT_BUILD_FLAGS="${SWIFT_BUILD_FLAGS:-}"
read -r -a BUILD_FLAGS <<< "$SWIFT_BUILD_FLAGS"
swift build "${BUILD_FLAGS[@]}" -c release --arch arm64
RELEASE_DIR="$(swift build "${BUILD_FLAGS[@]}" -c release --arch arm64 --show-bin-path)"

if [ ! -f "$RELEASE_DIR/$EXECUTABLE" ]; then
  echo "Build failed: $RELEASE_DIR/$EXECUTABLE not found" >&2
  exit 1
fi
if [ ! -d "$RELEASE_DIR/AudioWhisper_AudioWhisper.bundle" ]; then
  echo "Build failed: SwiftPM resource bundle not found" >&2
  exit 1
fi

rm -rf "$APP_NAME"
mkdir -p "$APP_NAME/Contents/MacOS" "$APP_NAME/Contents/Resources/bin"

cp "$RELEASE_DIR/$EXECUTABLE" "$APP_NAME/Contents/MacOS/"
cp Sources/ml_daemon.py "$APP_NAME/Contents/Resources/"
cp -R Sources/ml "$APP_NAME/Contents/Resources/"
find "$APP_NAME/Contents/Resources/ml" -name "__pycache__" -type d -exec rm -rf {} + 2>/dev/null || true
cp -R "$RELEASE_DIR/AudioWhisper_AudioWhisper.bundle" "$APP_NAME/Contents/Resources/"
cp Sources/Resources/pyproject.toml "$APP_NAME/Contents/Resources/"
cp LICENSE "$APP_NAME/Contents/Resources/LICENSE.txt"
cp CREDITS.md "$APP_NAME/Contents/Resources/CREDITS.md"

if [ -f "Sources/Resources/bin/uv" ]; then
  cp Sources/Resources/bin/uv "$APP_NAME/Contents/Resources/bin/uv"
elif command -v uv >/dev/null 2>&1; then
  cp "$(command -v uv)" "$APP_NAME/Contents/Resources/bin/uv"
fi
chmod +x "$APP_NAME/Contents/Resources/bin/uv" 2>/dev/null || true

# Reuse the installed app's generated icon when available.
if [ -f "/Applications/ScribeKitt.app/Contents/Resources/AppIcon.icns" ]; then
  cp "/Applications/ScribeKitt.app/Contents/Resources/AppIcon.icns" "$APP_NAME/Contents/Resources/"
fi

cat > "$APP_NAME/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$EXECUTABLE</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>ScribeKitt needs access to your microphone to record audio for transcription.</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
</dict>
</plist>
EOF

# Compile checked-hash bytecode before signing so Python never writes into the
# sealed bundle at runtime.
UV_BIN="$PWD/$APP_NAME/Contents/Resources/bin/uv"
if [ -x "$UV_BIN" ]; then
  UV_CACHE_DIR="${TMPDIR:-/tmp}/scribekitt-uv-cache" "$UV_BIN" run --no-project --python 3.11 \
    python -m compileall -q --invalidation-mode checked-hash -o 0 -o 1 -o 2 \
    "$APP_NAME/Contents/Resources"
elif command -v python3.11 >/dev/null 2>&1; then
  python3.11 -m compileall -q --invalidation-mode checked-hash -o 0 -o 1 -o 2 \
    "$APP_NAME/Contents/Resources"
fi

codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_NAME"
codesign --verify --verbose "$APP_NAME"

echo
echo "Built: $PWD/$APP_NAME"
echo "Bundle identifier: $BUNDLE_ID"
echo
echo "Next:"
echo "  1. Quit the installed ScribeKitt so both apps do not record at once."
echo "  2. defaults write $BUNDLE_ID ScribeKittModelRoot \"$PWD/.bark-models\""
echo "  3. open \"$PWD/$APP_NAME\""
echo
echo "The installed /Applications/ScribeKitt.app was not modified."
