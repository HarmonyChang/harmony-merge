#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/HarmonyMerge.app"
INSTALL_APP="/Applications/HarmonyMerge.app"
INSTALL_TO_APPS=0
LAUNCH_AFTER_INSTALL=1

for arg in "$@"; do
    case "$arg" in
        --install)
            INSTALL_TO_APPS=1
            ;;
        --no-launch)
            LAUNCH_AFTER_INSTALL=0
            ;;
        *)
            echo "Unknown option: $arg (supported: --install, --no-launch)" >&2
            exit 1
            ;;
    esac
done

CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
VERSION="${APP_VERSION:-0.5.1}"
BUILD_NUM="${APP_BUILD:-501}"

export PATH="$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET="14.0"

echo "==> [1/4] Building Rust core (release)..."
"$ROOT_DIR/scripts/build-rust.sh" --release

echo "==> [2/4] Building HarmonyMerge and mrg CLI (release)..."
swift build -c release --package-path "$ROOT_DIR/macos"

BIN_DIR="$ROOT_DIR/macos/.build/release"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$BIN_DIR/HarmonyMerge" "$MACOS_DIR/HarmonyMerge"
cp "$BIN_DIR/mrg" "$MACOS_DIR/mrg"
chmod +x "$MACOS_DIR/HarmonyMerge" "$MACOS_DIR/mrg"

echo "==> [3/4] Generating native macOS AppIcon.icns (Option A: Aurora Confluence) & Info.plist..."
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
ICON_SRC="$ROOT_DIR/macos/Resources/AppIcon-1024.png"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

if [[ ! -f "$ICON_SRC" ]]; then
    echo "Error: missing $ICON_SRC" >&2
    exit 1
fi

for spec in \
    "16:icon_16x16.png" \
    "32:icon_16x16@2x.png" \
    "32:icon_32x32.png" \
    "64:icon_32x32@2x.png" \
    "128:icon_128x128.png" \
    "256:icon_128x128@2x.png" \
    "256:icon_256x256.png" \
    "512:icon_256x256@2x.png" \
    "512:icon_512x512.png" \
    "1024:icon_512x512@2x.png"
do
    px="${spec%%:*}"
    name="${spec##*:}"
    sips -z "$px" "$px" "$ICON_SRC" --out "$ICONSET_DIR/$name" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>HarmonyMerge</string>
    <key>CFBundleExecutable</key>
    <string>HarmonyMerge</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.harmonychang.harmony-merge</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>HarmonyMerge</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key>
    <string>© 2026 HarmonyChang. All rights reserved.</string>
    <key>HarmonyGitHubRepository</key>
    <string>HarmonyChang/harmony-merge</string>
    <key>SUFeedURL</key>
    <string>https://github.com/HarmonyChang/harmony-merge/releases</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Files and Folders</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.item</string>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>使用 HarmonyMerge 比对</string>
            </dict>
            <key>NSMessage</key>
            <string>handleCompareService</string>
            <key>NSPortName</key>
            <string>HarmonyMerge</string>
            <key>NSSendTypes</key>
            <array>
                <string>NSFilenamesPboardType</string>
                <string>public.file-url</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> [4/4] Signing HarmonyMerge.app..."
ENTITLEMENTS="$ROOT_DIR/macos/Resources/HarmonyMerge.entitlements"
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$DEVELOPER_ID" "$MACOS_DIR/mrg"
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$DEVELOPER_ID" "$APP_BUNDLE"
    codesign --verify --deep --strict "$APP_BUNDLE"
    echo "==> Signed with Developer ID: $DEVELOPER_ID"
else
    codesign --force --deep --sign - "$APP_BUNDLE"
    echo "==> Ad-hoc signed locally (set DEVELOPER_ID env var for Hardened Runtime Developer ID signing)"
fi

echo "==> Bundle ready: $APP_BUNDLE"
echo "==> CLI binary:   $MACOS_DIR/mrg"

if [[ "$INSTALL_TO_APPS" -eq 1 ]]; then
    echo "==> [5/5] Installing to $INSTALL_APP and cleaning temporary bundle..."
    LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    pkill -x HarmonyMerge 2>/dev/null || true
    sleep 0.4

    BACKUP_APP=""
    if [[ -d "$INSTALL_APP" ]]; then
        BACKUP_APP="$(mktemp -d)/HarmonyMerge-backup.app"
        mv "$INSTALL_APP" "$BACKUP_APP"
    fi

    if /usr/bin/ditto "$APP_BUNDLE" "$INSTALL_APP"; then
        [[ -n "$BACKUP_APP" ]] && rm -rf "$(dirname "$BACKUP_APP")"
        /usr/bin/xattr -dr com.apple.quarantine "$INSTALL_APP" 2>/dev/null || true
        codesign --verify --deep --strict "$INSTALL_APP"
        "$LSREGISTER" -u "$APP_BUNDLE" 2>/dev/null || true
        rm -rf "$APP_BUNDLE"
        rmdir "$DIST_DIR" 2>/dev/null || true
        "$LSREGISTER" -f "$INSTALL_APP"
        echo "==> Installed:    $INSTALL_APP (temporary dist/HarmonyMerge.app cleaned)"
        echo "==> CLI binary:   $INSTALL_APP/Contents/MacOS/mrg"
        if [[ "$LAUNCH_AFTER_INSTALL" -eq 1 ]]; then
            open "$INSTALL_APP"
        fi
    else
        rm -rf "$INSTALL_APP"
        if [[ -n "$BACKUP_APP" && -d "$BACKUP_APP" ]]; then
            mv "$BACKUP_APP" "$INSTALL_APP"
            rm -rf "$(dirname "$BACKUP_APP")"
        fi
        echo "Error: failed to install $INSTALL_APP" >&2
        exit 1
    fi
fi
