#!/bin/bash
# GitHub Actions：在 Mac 上跑 InkbackCore 的單元測試。失敗會寫成註記並讓編譯失敗。
set -uo pipefail
mkdir -p build
LOG=build/test.log
if xcodebuild -project Inkback.xcodeproj -scheme InkbackTests -derivedDataPath build/TestData \
     -destination "platform=macOS,arch=$(uname -m)" ONLY_ACTIVE_ARCH=YES test >"${LOG}" 2>&1; then
  echo "::notice title=單元測試::通過 $(grep -cE "^Test Case .* passed" "${LOG}") 項，失敗 $(grep -cE "^Test Case .* failed" "${LOG}") 項"
else
  grep -E 'error:|failed' "${LOG}" | sort -u | head -n 8 | while IFS= read -r line; do
    echo "::error title=單元測試失敗::${line}"
  done
  tail -n 40 "${LOG}"
  exit 1
fi
