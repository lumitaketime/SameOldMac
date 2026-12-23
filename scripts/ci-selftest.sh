#!/bin/bash
# GitHub Actions：用範例書自動測試閱讀器，截圖與報告打包成 build/selftest.zip。
# 有項目沒通過只寫成警告，不擋 DMG：截圖要先拿得到，才看得出問題在哪裡。
set -uo pipefail
APP="${DERIVED:-build/DerivedData}/Build/Products/Release/Inkback.app"
OUT="${PWD}/build/selftest"
rm -rf "${OUT}" && mkdir -p "${OUT}"

"${APP}/Contents/MacOS/Inkback" --self-test "${OUT}" >build/selftest.log 2>&1 &
PID=$!
for _ in $(seq 1 480); do
  kill -0 "${PID}" 2>/dev/null || break
  sleep 1
done
if kill -0 "${PID}" 2>/dev/null; then
  echo "::warning title=閱讀器測試::8 分鐘沒有跑完，已停止"
  screencapture -x "${OUT}/screen.png" || true
  kill -9 "${PID}"
fi
wait "${PID}" 2>/dev/null
CODE=$?

SHOTS=$(find "${OUT}/shots" -name '*.png' 2>/dev/null | wc -l | tr -d ' ')
if [ ! -f "${OUT}/result.txt" ]; then
  echo "::warning title=閱讀器測試::沒有產生結果（結束代碼 ${CODE}，截圖 ${SHOTS} 張）：$(tail -n 5 build/selftest.log | tr '\n' ' ')"
elif [ "$(head -n 1 "${OUT}/result.txt")" = "PASS" ]; then
  echo "::notice title=閱讀器測試::全部通過，截圖 ${SHOTS} 張"
else
  tail -n +2 "${OUT}/result.txt" | head -n 8 | while IFS= read -r line; do
    echo "::warning title=閱讀器測試沒通過::${line}"
  done
fi
cp build/selftest.log "${OUT}/app.log"
(cd "${OUT}" && zip -qr ../selftest.zip . -x 'library-data/*')
exit 0
