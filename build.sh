#!/bin/zsh
# Builds Caffeinated.app into ./build. Pass --install to also copy it to ~/Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Caffeinated.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "☕ Grinding beans (compiling)…"
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 -o build/Caffeinated-arm64 Sources/main.swift
swiftc -O -swift-version 5 -target x86_64-apple-macos13.0 -o build/Caffeinated-x86_64 Sources/main.swift
lipo -create build/Caffeinated-arm64 build/Caffeinated-x86_64 -output "$APP/Contents/MacOS/Caffeinated"
rm build/Caffeinated-arm64 build/Caffeinated-x86_64

echo "☕ Pouring the icon…"
swift Tools/make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Caffeinated</string>
    <key>CFBundleDisplayName</key><string>Caffeinated</string>
    <key>CFBundleIdentifier</key><string>local.caffeinated.menubar</string>
    <key>CFBundleExecutable</key><string>Caffeinated</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "✅ Fresh pot ready: $APP"

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p ~/Applications
    pkill -x Caffeinated 2>/dev/null || true
    rm -rf ~/Applications/Caffeinated.app
    cp -R "$APP" ~/Applications/
    open ~/Applications/Caffeinated.app
    echo "✅ Installed to ~/Applications and launched — look for the cup in your menu bar."
fi
