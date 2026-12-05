#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CONF="${1:-release}"
APP="$ROOT/.build/app/Coda Local.app"
swift build -c "$CONF" --product Coda
BIN="$(swift build -c "$CONF" --show-bin-path)/Coda"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Coda"
cp LICENSE COPYING "$APP/Contents/Resources/"
cp -R ThirdPartyNotices "$APP/Contents/Resources/"
cp Sources/Coda/Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Coda</string>
<key>CFBundleIdentifier</key><string>com.captiondylan.coda.local</string>
<key>CFBundleName</key><string>Coda Local</string>
<key>CFBundleDisplayName</key><string>Coda Local</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.4</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if [[ -d AppIcon.icon ]]; then
  xcrun actool AppIcon.icon --compile "$APP/Contents/Resources" --output-partial-info-plist "$ROOT/.build/app/icon-partial.plist" --app-icon AppIcon --enable-on-demand-resources NO --development-region zh-Hans --target-device mac --minimum-deployment-target 15.0 --platform macosx
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$APP/Contents/Info.plist"
fi
codesign --force --sign - --entitlements Scripts/CodaLocal.entitlements "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
