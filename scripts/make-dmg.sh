#!/bin/bash
# 產生 build/Inkback.dmg：XcodeGen 產生專案 → Release 編譯 → 確認簽章 → hdiutil 包成 DMG。
# 在 GitHub Actions 的 Mac 機器上執行；裝了 Xcode 與 XcodeGen 的 Mac 也能直接執行。
# 已經編譯好時，用 SKIP_BUILD=1 只做打包。
set -euo pipefail
cd "$(dirname "$0")/.."

DERIVED="${DERIVED:-build/DerivedData}"
APP="${DERIVED}/Build/Products/Release/Inkback.app"
DMG="build/Inkback.dmg"
STAGE="build/dmg-root"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  xcodegen generate
  xcodebuild -project Inkback.xcodeproj -scheme Inkback -configuration Release \
    -derivedDataPath "${DERIVED}" -destination 'generic/platform=macOS' build
fi

if [ ! -d "${APP}" ]; then
  echo "找不到 ${APP}，請先編譯" >&2
  exit 1
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")

# Xcode 已經用臨時簽章（ad-hoc）簽好，這裡只確認簽章完整
codesign --verify --deep --strict "${APP}"

rm -rf "${STAGE}" "${DMG}"
mkdir -p "${STAGE}"
ditto "${APP}" "${STAGE}/Inkback.app"
ln -s /Applications "${STAGE}/應用程式"

# hdiutil 在 GitHub 的機器上偶爾回報「資源忙碌」，失敗就重試
for attempt in 1 2 3; do
  if hdiutil create -volname "Inkback ${VERSION}" -srcfolder "${STAGE}" -ov -format UDZO "${DMG}"; then
    break
  fi
  if [ "${attempt}" = "3" ]; then
    echo "hdiutil 連續三次失敗" >&2
    exit 1
  fi
  sleep 5
done
hdiutil verify "${DMG}"
rm -rf "${STAGE}"
echo "已產生 ${DMG}（Inkback ${VERSION}，$(du -h "${DMG}" | cut -f1)）"
