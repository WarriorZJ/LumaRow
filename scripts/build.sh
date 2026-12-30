#!/bin/bash
# 编译并打包成 build/LumaRow.app
#   ./scripts/build.sh       # 只打 .app
#   ./scripts/build.sh dmg   # 额外打 build/LumaRow-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."

MAKE_DMG=false
if [[ "${1:-}" == "dmg" ]]; then
    MAKE_DMG=true
fi

APP_NAME="LumaRow"
APP="build/$APP_NAME.app"
source scripts/swift-env.sh
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

# 打包前把 VERSION 同步进 Info.plist，避免版本漂移
./scripts/bump-version.sh

echo "Building $APP_NAME (arm64)..."
BIN_FILE="build/$APP_NAME"
xcrun swiftc "${swift_flags[@]}" -O -module-name "$APP_NAME" Sources/LumaRow/*.swift -o "$BIN_FILE"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_FILE" "$APP/Contents/MacOS/$APP_NAME"
strip -S "$APP/Contents/MacOS/$APP_NAME" || true
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp NOTICE.md "$APP/Contents/Resources/NOTICE.md"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/NowPlaying "$APP/Contents/Resources/NowPlaying"
# 音乐组件适配层：随 App 重签，避免外层签名后内层签名失效
codesign --force --sign "$( [[ "$SIGN_IDENTITY" == "-" ]] && echo - || echo "$SIGN_IDENTITY")" \
    "$APP/Contents/Resources/NowPlaying/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter"
echo "Version: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist"))"

# 固定 identifier，减轻辅助功能 TCC 因签名抖动反复失效（ad-hoc 仍会在二进制变更后失效）
case "$SIGN_IDENTITY" in
    -) codesign --force --sign - --identifier io.lumarow.mac "$APP" ;;
    "Developer ID"*)
        codesign --force --options runtime --timestamp=none --sign "$SIGN_IDENTITY" "$APP" ;;
    *) codesign --force --sign "$SIGN_IDENTITY" "$APP" ;;
esac

codesign --verify --strict --deep --verbose=2 "$APP"
codesign --verify --strict "$APP/Contents/Resources/NowPlaying/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter"
echo "Signed with: $SIGN_IDENTITY"
echo "Built $APP"

if [[ "$MAKE_DMG" == true ]]; then
    VERSION="$(sed -n '1p' VERSION)"
    DMG="build/${APP_NAME}-${VERSION}.dmg"
    STAGING="build/dmg-staging"
    rm -rf "$STAGING" "$DMG"
    mkdir -p "$STAGING"
    cp -R "$APP" "$STAGING/"
    ln -s /Applications "$STAGING/Applications"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -format UDZO "$DMG" -ov >/dev/null
    rm -rf "$STAGING"
    hdiutil verify "$DMG"
    echo "DMG: $DMG"
fi

echo "Run: open $APP"
