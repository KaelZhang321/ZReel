#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MACOS_DIR/.." && pwd)"
DIST_DIR="$MACOS_DIR/dist"
APP_NAME="ZReel"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
DMG_PATH="$DIST_DIR/$APP_NAME.dmg"

echo "==> 1/5 Building Rust zreel-engine sidecar (release)..."
cd "$REPO_ROOT/engine"
cargo build --release
ENGINE_BIN="$REPO_ROOT/engine/target/release/zreel-engine"

echo "==> 2/5 Building SwiftUI ZReel app (release)..."
cd "$MACOS_DIR"
swift build -c release
APP_BIN="$(swift build -c release --show-bin-path)/$APP_NAME"

echo "==> 3/5 Assembling $APP_NAME.app bundle with Helpers/zreel-engine & AppIcon.icns..."
rm -rf "$APP_BUNDLE" "$DMG_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"
cp "$APP_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ENGINE_BIN" "$APP_BUNDLE/Contents/Helpers/zreel-engine"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME" "$APP_BUNDLE/Contents/Helpers/zreel-engine"

# Bundle standalone static ffmpeg into Contents/Helpers/ffmpeg when available (zero Homebrew dylib deps)
FFMPEG_CANDIDATE="${ZREEL_BUNDLE_FFMPEG_PATH:-$HOME/.local/bin/ffmpeg}"
if [ -x "$FFMPEG_CANDIDATE" ]; then
    if ! otool -L "$FFMPEG_CANDIDATE" | tail -n +2 | grep -qvE '^\s*(/usr/lib/|/System/Library/)'; then
        cp "$FFMPEG_CANDIDATE" "$APP_BUNDLE/Contents/Helpers/ffmpeg"
        chmod +x "$APP_BUNDLE/Contents/Helpers/ffmpeg"
        echo "✅ Bundled standalone static ffmpeg into Contents/Helpers/ffmpeg"
    else
        echo "ℹ️ Skipping dynamic ffmpeg ($FFMPEG_CANDIDATE); runtime will auto-detect system ffmpeg"
    fi
fi
bash "$SCRIPT_DIR/generate-icon.sh" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>ZReel</string>
    <key>CFBundleExecutable</key>
    <string>ZReel</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.kaelzhang.zreel</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ZReel</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.6.0</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>Magnet URI</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>magnet</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>BitTorrent File</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>torrent</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Video Media File</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>mkv</string>
                <string>mp4</string>
                <string>mov</string>
                <string>avi</string>
                <string>ts</string>
                <string>m2ts</string>
                <string>webm</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Comic Archive File</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>cbz</string>
                <string>zip</string>
            </array>
        </dict>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>ZReel 需要访问局域网以发现 DLNA/UPnP 电视设备并进行本地投屏播放。</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> 4/5 Ad-hoc code signing $APP_NAME.app..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> 5/5 Packaging $APP_NAME.dmg..."
DMG_STAGING="$(mktemp -d)"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$DMG_STAGING"

echo ""
echo "✅ ZReel native macOS build succeeded:"
echo "   App: $APP_BUNDLE"
echo "   DMG: $DMG_PATH"
