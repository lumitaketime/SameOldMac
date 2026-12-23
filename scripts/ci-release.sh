#!/bin/bash
# GitHub Actions：把 build/Inkback.dmg 發布成 Release「inkback-dev-build」（每次覆蓋）。
# 雲端的 Claude 用 gh release download 取回，再傳給使用者。
set -euo pipefail

TAG="${TAG:-inkback-dev-build}"
DMG="build/Inkback.dmg"
APP="${DERIVED:-build/DerivedData}/Build/Products/Release/Inkback.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")
SHORT="${GITHUB_SHA:0:7}"
SUM=$(shasum -a 256 "${DMG}" | cut -d' ' -f1)
SIZE=$(du -h "${DMG}" | cut -f1)

gh release delete "${TAG}" --yes --cleanup-tag >/dev/null 2>&1 || true
gh release create "${TAG}" "${DMG}" --prerelease --target "${GITHUB_SHA}" \
  --title "Inkback 開發版 ${VERSION}（${SHORT}）" \
  --notes "分支 ${GITHUB_REF_NAME} 最新一次編譯成功的版本（提交 ${SHORT}）。

下載 Inkback.dmg，雙擊打開，把 Inkback 拖到「應用程式」。第一次打開會被擋，到「系統設定 → 隱私權與安全性」按「仍要打開」。

SHA-256：${SUM}"
if [ -f build/selftest.zip ]; then
  gh release upload "${TAG}" build/selftest.zip --clobber
fi
echo "::notice title=DMG 已發布::Release ${TAG}：Inkback ${VERSION}，提交 ${SHORT}，${SIZE}，SHA-256 ${SUM}"
