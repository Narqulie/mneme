#!/bin/bash
# Build a release Mneme.app into dist/. VERSION=1.2.3 sets the version.
# SIGN_ID="Developer ID Application: …" signs it for notarization (hardened runtime, secure timestamp);
# without it the app is ad-hoc signed for local use.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=${VERSION:-0.0.0}
swift build -c release --product Mneme
BIN=$(swift build -c release --product Mneme --show-bin-path)/Mneme
APP=dist/Mneme.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Mneme"
# The Icon Composer file compiles to Assets.car (Liquid Glass icon) plus AppIcon.icns for older systems.
xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist /dev/null >/dev/null
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Mneme</string>
<key>CFBundleDisplayName</key><string>Mneme</string>
<key>CFBundleIdentifier</key><string>com.narqulie.mneme</string>
<key>CFBundleExecutable</key><string>Mneme</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.games</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>com.narqulie.mneme</string><key>CFBundleURLSchemes</key><array><string>mneme</string></array></dict></array>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSLocalNetworkUsageDescription</key><string>Mneme checks whether your streaming PC is on and can wake it.</string>
</dict></plist>
PLIST
if [ -n "${SIGN_ID:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "built $APP"
