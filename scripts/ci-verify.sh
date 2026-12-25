#!/bin/bash
# GitHub Actions：檢查編譯出來的 App 與命令列工具。
# 結果寫成註記（::notice / ::error），Claude 從 GitHub 的檢查結果讀取。
set -euo pipefail

PRODUCTS="${DERIVED:-build/DerivedData}/Build/Products/Release"
APP="${PRODUCTS}/Inkback.app"
CLI="${APP}/Contents/Helpers/inkback"

main() {
  if [ ! -d "${APP}" ]; then
    echo "::error title=找不到 App::${APP} 不存在"
    ls -la "${PRODUCTS}" || true
    exit 1
  fi
  if [ ! -x "${CLI}" ]; then
    echo "::error title=App 裡找不到命令列工具::${CLI} 不存在"
    find "${APP}/Contents" -maxdepth 2 | head -n 40
    exit 1
  fi

  local v_cli v_build v_app min_os
  v_cli=$("${CLI}" --version)
  v_build=$("${PRODUCTS}/inkback" --version)
  v_app=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")
  min_os=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "${APP}/Contents/Info.plist")
  echo "::notice title=inkback --version（App 內）::${v_cli}"
  echo "::notice title=inkback --version（編譯資料夾）::${v_build}"
  echo "::notice title=App 版本::${v_app}（最低 macOS ${min_os}）"
  if [ "${v_cli}" != "inkback ${v_app}" ]; then
    echo "::error title=版本不一致::命令列印出「${v_cli}」，App 是 ${v_app}。請讓 InkbackCore.version 與 project.yml 的 MARKETING_VERSION 一致。"
    exit 1
  fi

  codesign --verify --deep --strict "${APP}"
  echo "::notice title=簽章::$(codesign -dv "${APP}" 2>&1 | grep -E '^(Identifier|Signature)=' | tr '\n' ' ')"
  if [ ! -f "${APP}/Contents/Resources/AppIcon.icns" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "${APP}/Contents/Info.plist")" != "AppIcon" ]; then
    echo "::error title=圖示::App 裡沒有圖示"
    ls "${APP}/Contents/Resources" || true
    exit 1
  fi
  echo "::notice title=圖示::AppIcon.icns $(stat -f %z "${APP}/Contents/Resources/AppIcon.icns") 位元組"

  local archs
  archs=$(lipo -archs "${APP}/Contents/MacOS/Inkback")
  echo "::notice title=架構::${archs}"
  case " ${archs} " in
    *" arm64 "*) ;;
    *) echo "::error title=架構::App 沒有 Apple 晶片（arm64）版本：${archs}"; exit 1 ;;
  esac

  # 打開 App 6 秒，確認不會一打開就當掉
  "${APP}/Contents/MacOS/Inkback" &
  local pid=$! code=0
  sleep 6
  if kill -0 "${pid}" 2>/dev/null; then
    echo "::notice title=啟動測試::App 打開 6 秒沒有當掉"
    kill "${pid}"
  else
    wait "${pid}" || code=$?
    echo "::error title=啟動測試::App 一打開就結束了（結束代碼 ${code}）"
    exit 1
  fi
}

mkdir -p build
main 2>&1 | tee build/verify.log
