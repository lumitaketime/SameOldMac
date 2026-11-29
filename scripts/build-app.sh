#!/usr/bin/env bash
# 編譯並打包成 SameOldMac.app（輸出在 build/ 資料夾）
#   ./scripts/build-app.sh            # 編譯
#   ./scripts/build-app.sh --install  # 編譯後複製到「應用程式」資料夾並開啟
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="SameOldMac"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUT="build"
APP="$OUT/$APP_NAME.app"

echo "▸ 編譯 $APP_NAME $VERSION …"
# 先試 Universal（Apple 晶片 + Intel，需要完整 Xcode）；只有 Command Line Tools 時改編譯本機架構
if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
    BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
    echo "  Universal binary ✓"
else
    echo "  （找不到完整 Xcode，改為只編譯本機架構）"
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"
fi

echo "▸ 組裝 .app …"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

echo "▸ Ad-hoc 簽名 …"
codesign --force --sign - --timestamp=none "$APP"

echo "▸ 壓縮 …"
rm -f "$OUT/$APP_NAME.zip"
(cd "$OUT" && ditto -c -k --keepParent "$APP_NAME.app" "$APP_NAME.zip")

echo "▸ 製作 DMG 安裝檔 …"
STAGE="$OUT/dmg-stage"
rm -rf "$STAGE" "$OUT/$APP_NAME.dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
for attempt in 1 2 3; do
    if hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$OUT/$APP_NAME.dmg" >/dev/null; then
        break
    fi
    echo "  hdiutil 失敗，重試 ($attempt)…"; sleep 3
done
rm -rf "$STAGE"

echo "✓ 完成：${APP}、$OUT/$APP_NAME.zip、$OUT/$APP_NAME.dmg"

if [ "${1:-}" = "--install" ]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" /Applications/
    open "/Applications/$APP_NAME.app"
    echo "✓ 已安裝到 /Applications 並啟動（看右上角選單列的圖示）"
fi
