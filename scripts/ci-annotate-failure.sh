#!/bin/bash
# GitHub Actions：編譯失敗時，把紀錄檔裡的錯誤寫成註記。
# 雲端的 Claude 讀不到 Actions 的完整紀錄，只讀得到檢查結果的註記。
set -uo pipefail

# 註記內容要把 % 與換行編碼
enc() { awk 'BEGIN { ORS = "%0A" } { gsub(/%/, "%25"); gsub(/\r/, ""); print }'; }

count=0
for f in $(ls -t build/*.log 2>/dev/null); do
  count=$((count + 1))
  [ "${count}" -gt 3 ] && break
  name=$(basename "${f}" .log)
  errors=$(grep -E 'error:|Error:|BUILD FAILED|failed:|FAILED' "${f}" | grep -v '^::' | cut -c1-300 | head -n 25)
  if [ -n "${errors}" ]; then
    echo "::error title=${name} 的錯誤行::$(printf '%s\n' "${errors}" | enc | head -c 8000)"
  fi
  echo "::error title=${name} 的最後 30 行::$(tail -n 30 "${f}" | cut -c1-300 | enc | head -c 8000)"
done
if [ "${count}" -eq 0 ]; then
  echo "::error title=沒有紀錄檔::失敗發生在寫出紀錄檔之前（取出程式碼或安裝工具的步驟）"
fi
