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
# 製書測試：假的掃描 PDF → 辨識 → EPUB／TXT → 算錯字率
CLI="${APP}/Contents/Helpers/inkback"
limit() { perl -e 'alarm shift; exec @ARGV or die' "$@"; }   # Mac 沒有 timeout 指令
OCR="${OUT}/ocr"
limit 60 "${CLI}" ai >"${OUT}/ai.log" 2>&1 || echo "::warning title=AI 狀態檢查::$(tail -c 300 "${OUT}/ai.log" | tr '\n' ' ')"
if limit 60 "${CLI}" sample-scan "${OCR}" >build/ocr.log 2>&1; then
  for kind in horizontal vertical; do
    if limit 240 "${CLI}" make "${OCR}/${kind}.pdf" --out "${OCR}/${kind}" --title "論語讀本" >"${OCR}/${kind}.log" 2>&1; then
      echo "::notice title=製書測試 ${kind}::$(grep 完成 "${OCR}/${kind}.log")；$("${CLI}" eval "${OCR}/${kind}/output/book.txt" --truth "${OCR}/${kind}.truth.txt")"
    else
      echo "::warning title=製書測試 ${kind} 沒通過::$(tail -c 600 "${OCR}/${kind}.log" | tr '\r\n' '  ')"
    fi
  done
  # 橫排放大倍率的實驗（SPEC 第 10 節）
  for px in 32 64; do
    if limit 200 "${CLI}" make "${OCR}/horizontal.pdf" --out "${OCR}/h${px}" --title "論語讀本" --char-pixels ${px} >"${OCR}/h${px}.log" 2>&1; then
      echo "::notice title=放大到 ${px} 像素::$("${CLI}" eval "${OCR}/h${px}/output/book.txt" --truth "${OCR}/horizontal.truth.txt")"
    fi
  done
else
  echo "::warning title=製書測試::產生不了範例掃描檔：$(tail -n 3 build/ocr.log | tr '\n' ' ')"
fi
cp build/selftest.log "${OUT}/app.log"
(cd "${OUT}" && zip -qr ../selftest.zip . -x 'library-data/*')
exit 0
