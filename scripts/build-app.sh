#!/bin/bash
# Builds the menu-bar app and wraps it in a signed bundle at build/G305.app.
# A bundle is needed for a menu-bar-only app (LSUIElement) and for launch at login.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product G305Menu

APP=build/G305.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/G305Menu "$APP/Contents/MacOS/G305"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.g305driver.G305</string>
    <key>CFBundleName</key><string>G305</string>
    <key>CFBundleDisplayName</key><string>G305</string>
    <key>CFBundleExecutable</key><string>G305</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>Unofficial; not affiliated with Logitech.</string>
</dict>
</plist>
PLIST

# Sign with a valid Apple Development certificate if there is one (or $SIGN_IDENTITY).
# A stable signature keeps the Accessibility permission across rebuilds; an ad-hoc
# signature changes every build, so macOS asks again each time.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning \
    | grep 'Apple Development' | grep -v CSSMERR | head -1 | awk '{print $2}')}"
if [ -n "$IDENTITY" ]; then
    codesign --force --options runtime --sign "$IDENTITY" "$APP"
else
    echo "No Apple Development certificate found; signing ad-hoc."
    codesign --force --sign - "$APP"
fi
echo "Built $APP"
