#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache"
swift build -c release --disable-sandbox
app="$PWD/dist/SpaceBar.app"
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
printf '1\n' > "$app/Contents/Resources/focus-protocol-v1"
cp .build/release/SpaceBar "$app/Contents/MacOS/SpaceBar"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SpaceBar</string>
<key>CFBundleIdentifier</key><string>local.spacebar.app</string>
<key>CFBundleName</key><string>SpaceBar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
spacebar_build_hash=$(shasum -a 256 "$app/Contents/MacOS/SpaceBar" | cut -d ' ' -f 1)
/usr/libexec/PlistBuddy -c "Add :SpaceBarBuildSHA string $spacebar_build_hash" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$app"
