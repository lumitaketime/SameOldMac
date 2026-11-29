# SameOldMac

**換了新的 PROLED MacBook Pro，但不想讓別人一眼看出來？**
SameOldMac 會自動抓你的桌布，在靈動島的位置畫上一個舊款 MacBook Pro 的瀏海（或把整條選單列塗黑），再順手幫你關掉背面發光的 Apple 標誌，讓新電腦看起來還是那台舊的。

*Got the new PROLED MacBook Pro but want it to look like your old one? SameOldMac paints a classic notch (or a black menu bar) onto your wallpaper to hide the Dynamic Island, and can switch off the glowing rear Apple logo. [English below ↓](#english)*

![預覽](docs/preview.png)

## 為什麼做得到

- **OLED 的黑是真的不發光**：桌布上畫的黑色和鏡頭周圍的黑一模一樣，看不出邊界。
- **自動跟著你的桌布**：換桌布、切換桌面空間、接上螢幕時都會自動重新產生，不用自己修圖。
- **高度不寫死**：新款的鏡頭開孔比舊瀏海**低**，選單列也比較**深**。SameOldMac 直接讀取 macOS 回報的選單列高度與安全區（鏡頭底部），一定蓋到靈動島下緣。
- **瀏海形狀照舊機實拍比例**：寬約 37 mm、高約 6.4 mm（370 × 64 面板像素），下方圓角半徑約為高度的 0.35，上方接螢幕邊緣處的內凹弧約為高度的 0.17（依實拍照片逐像素量測，見 [對照圖](docs/notch-compare.png)）。依你的螢幕實體大小換算，不管哪種顯示解析度都一樣大。

## 功能

- **三種樣式**（加上「關閉」就是四種畫面）
  - **① 仿舊款瀏海（透明選單列）**（預設）：只在中間畫舊款瀏海，跟現在 macOS 的透明選單列搭配
  - **② 仿舊款瀏海＋半透明選單列**：再加上舊版 macOS（12–15）那種毛玻璃選單列，自動跟著深／淺色模式
  - **③ 全黑選單列**：整條選單列變黑，靈動島完全消失
- **關閉背面 Apple 標誌發光**：舊款沒有發光標誌，這個最容易露餡。使用 [Apple 官方公布的方法](https://support.apple.com/en-us/149248)，需要輸入一次管理者密碼（由 macOS 原生視窗詢問，App 看不到密碼）
- **保留動態桌布**：會隨時間或深／淺色變化的 .heic 桌布處理後仍然會變
- **尊重你的桌布設定**：填滿／符合螢幕／延展都照原本效果
- **一鍵還原**：暫停或結束時換回原本的桌布，不會改動你的原始檔案
- **螢幕量測資料**：顯示選單列高度、鏡頭位置、黑色區域高度等數值，方便核對
- **可隱藏選單列圖示**：完全看不出有裝這個 App
- 高度、瀏海寬度可微調；預設只處理內建螢幕；開機自動啟動；繁體中文／英文介面

## 安裝

### 方法一：下載編譯好的版本

1. 到 [Releases](../../releases) 下載 `SameOldMac.zip`，解壓縮
2. 把 `SameOldMac.app` 拖到「應用程式」資料夾
3. 第一次開啟會被 macOS 擋下（沒有付費開發者簽章）：到 **系統設定 › 隱私權與安全性**，往下捲按「**強制打開**」
4. 右上角選單列出現 SameOldMac 圖示就開始運作

### 方法二：自己編譯

需要 macOS 13 以上，並先裝好開發工具（終端機執行一次 `xcode-select --install`）。

```bash
cd ~/Downloads/SameOldMac        # 進到專案資料夾（依你解壓縮的位置調整）
bash scripts/build-app.sh --install
```

## 使用

點選單列上的 SameOldMac 圖示：

| 選項 | 說明 |
|---|---|
| 偽裝成舊款 | 開／關（⌘E） |
| 樣式 | 仿舊款瀏海（透明）／仿舊款瀏海＋半透明選單列／全黑選單列 |
| 高度微調 | 瀏海和選單列一起加高或降低；靈動島邊緣還露出來就加高 2～4 pt |
| 瀏海寬度 | 「自動」＝舊款瀏海實體寬度；也可手動指定 |
| 背面 Apple 標誌 | 關閉發光／恢復預設 |
| 也套用到外接螢幕 | 預設只處理內建螢幕 |
| 結束時還原原本的桌布 | 預設開啟 |
| 隱藏選單列圖示… | 連 SameOldMac 自己的圖示也藏起來；要叫回來，再從「應用程式」或 Spotlight 打開一次 SameOldMac |
| 登入時自動啟動 | 需要先把 App 放到「應用程式」資料夾 |
| 螢幕量測資料… | 顯示並可拷貝量測數值 |

## 還是可能露餡的地方

- **靈動島展開時**：播音樂、AirDrop、來電等「即時動態」會讓靈動島變大，那是系統畫在桌布之上的
- **仿舊款瀏海可能比舊機的瀏海略高**：寬度、圓角照舊機，但高度一定要蓋到新款比較低的鏡頭下緣
- **全螢幕 App、選單列自動隱藏**時看不到桌布；開啟「輔助使用 › 減少透明度」時選單列會變實心灰
- **影片型動態桌布**（空拍影片）無法處理，請改用一般圖片或 .heic 動態桌布
- 觸控螢幕、較輕的機身等硬體差異，軟體沒辦法處理 😉
- Apple 標誌的設定會套用到這台 Mac 的所有使用者帳號，轉移到新 Mac 時也會跟著過去

## 原理

1. `NSWorkspace.desktopImageURL(for:)` 讀出目前桌布
2. `NSScreen.safeAreaInsets`、選單列高度、`auxiliaryTopLeftArea/RightArea` 算出鏡頭位置；`CGDisplayScreenSize` 換算舊款瀏海的實體寬度
3. Core Graphics 依原本的縮放方式合成到螢幕解析度，再畫上黑色區域；動態桌布逐張處理並保留 `apple_desktop` 中繼資料
4. `setDesktopImageURL` 套用；每 2 秒輕量檢查一次桌布路徑
5. Apple 標誌：以管理者權限執行 `defaults write com.apple.CoreBrightness LEBacklightMode -int 0`（恢復則是 `defaults delete`）

## 跟現有工具比較

| | 開源 | 仿舊款瀏海 | 動態桌布 | Apple 標誌開關 |
|---|---|---|---|---|
| [TopNotch](https://topnotch.app) | ✗（免費） | ✗ | ✓ | ✗ |
| [no_notch](https://github.com/box-kr/no_notch) | ✓ | ✗ | – | ✗ |
| **SameOldMac** | ✓ | ✓ | ✓ | ✓ |

## 命令列（進階）

```bash
SameOldMac.app/Contents/MacOS/SameOldMac --render 輸入.jpg 輸出 --size 3024x1986 --band 48 --mode classicNotch
SameOldMac.app/Contents/MacOS/SameOldMac --inspect 桌布.heic
```

## 參與開發

歡迎 Issue 和 Pull Request。每次 push 都會在 GitHub Actions 的 macOS 上自動編譯與測試；推送 `v` 開頭的 tag（例如 `v0.1.0`）會自動發佈到 Releases。

## 授權

[MIT](LICENSE)

---

<a name="english"></a>
## English

SameOldMac is a tiny open‑source menu bar app (macOS 13+) for people who upgraded to the PROLED MacBook Pro but would rather keep it low‑key.

- **Classic notch** (default): paints an old‑MacBook‑Pro notch (≈37 × 6.4 mm, real proportions and fillets) over the Dynamic Island
- **Classic notch + translucent menu bar**: adds the frosted menu bar of macOS 12–15, following light/dark mode
- **Black menu bar**: paints the whole bar black — black OLED pixels are off, so the island disappears
- Heights come from macOS (menu bar height and safe‑area inset), because the PROLED camera cutout sits lower than the old notch
- **Turn off the glowing rear Apple logo** using Apple's documented `defaults write com.apple.CoreBrightness LEBacklightMode -int 0` (admin password asked by macOS)
- Keeps dynamic HEIC wallpapers dynamic, honors fill/fit/stretch, restores your wallpaper on pause/quit

Build: `bash scripts/build-app.sh --install`. Not covered: expanded Live Activities, full‑screen apps, auto‑hidden menu bar, video wallpapers, *Reduce transparency*.
