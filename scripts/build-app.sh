#!/bin/bash
# Builds Rondelle.app into ./build (universal binary when possible, ad-hoc signed).
# Usage: ./scripts/build-app.sh            -> build/Rondelle.app
#        VERSION=0.3.0 BUILD_NUMBER=4 ./scripts/build-app.sh
#        KEEP_PERMISSIONS=1 ./scripts/build-app.sh   -> leaves the permissions of the installed copy alone
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Rondelle"
BUNDLE_ID="${BUNDLE_ID:-app.rondelle.Rondelle}"
VERSION="${VERSION:-0.2.1}"
BUILD_NUMBER="${BUILD_NUMBER:-3}"
OUT_DIR="build"
APP="$OUT_DIR/$APP_NAME.app"

echo "==> Building $APP_NAME $VERSION"
if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
    BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
    echo "    universal binary (arm64 + x86_64)"
else
    echo "    universal build failed, falling back to native architecture"
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"

if [ ! -f "$OUT_DIR/AppIcon.icns" ]; then
    echo "==> Generating app icon"
    swift scripts/make-icon.swift "$OUT_DIR/AppIcon.icns"
fi
cp "$OUT_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>LSMultipleInstancesProhibited</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>Rondelle controls other apps only for what you add to the ring or turn on in Settings: music, browser tabs, the Trash, dark mode and your own scripts.</string>
    <key>NSHumanReadableCopyright</key><string>Open source under the MIT License.</string>
</dict>
</plist>
PLIST

# The app's own text is translated in code. These folders tell macOS which languages it speaks, so that system
# windows (Open panel, About) and app names come up in the same language.
for language in en zh-Hans; do
    mkdir -p "$APP/Contents/Resources/$language.lproj"
    printf 'CFBundleDisplayName = "%s";\n' "$APP_NAME" > "$APP/Contents/Resources/$language.lproj/InfoPlist.strings"
done
printf 'NSAppleEventsUsageDescription = "%s";\n' "Rondelle 只会为你添加到圆环或在设置里打开的功能控制其他应用：音乐、浏览器标签页、废纸篓、深色模式和你自己的脚本。" \
    >> "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"

echo "==> Signing (ad-hoc)"
codesign --force --deep --sign - "$APP" >/dev/null

# An ad-hoc signature changes with every build, so macOS stops honouring the permissions given to the previous one
# while still showing them as switched on. Clear those leftovers (for Rondelle only); macOS will ask again.
if [ -z "${KEEP_PERMISSIONS:-}" ]; then
    tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
    tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
fi

echo "==> Done: $APP"
