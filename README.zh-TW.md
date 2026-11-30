<p align="center">
  <img src="Resources/AppIcon-1024.png" width="160" alt="SameOldMac 圖示">
</p>

<h1 align="center">SameOldMac</h1>

<p align="center">
  <b>換了新的 PROLED MacBook Pro，但不想讓別人一眼看出來？</b><br>
  SameOldMac 會自動抓你的桌布，在動態島的位置畫上舊款 MacBook Pro 的瀏海（或把整條選單列塗黑），<br>
  還能關掉背面發光的 Apple 標誌，讓新電腦看起來還是那台舊的。
</p>

<p align="center">
  <a href="../../releases/latest">下載</a> ·
  <a href="README.md">English</a> ·
  <a href="README.ja.md">日本語</a> ·
  由 <a href="https://github.com/lumitaketime">lumitaketime</a> 製作，來自台灣 🇹🇼
</p>

![預覽](docs/preview.png)

## 開發初衷

這一代的 MacBook Pro 很棒，終於變得輕薄。但我不希望在咖啡廳裡，所有人都盯著我螢幕背面那顆發光的蘋果；也不希望在辦公室裡，每個同事都注意到我螢幕上的動態島。

所以我做了 SameOldMac，讓新電腦看起來還是原本那台，也分享給同樣想低調使用新電腦的你。

—— [lumitaketime](https://github.com/lumitaketime)，來自台灣

## 為什麼做得到

- **OLED 的黑是真的不發光**：桌布上畫的黑色和鏡頭周圍的黑一模一樣，看不出邊界。
- **自動跟著你的桌布**：換桌布、切換桌面空間、接上螢幕時都會自動重新產生，不用自己修圖。
- **高度不寫死**：新款的鏡頭開孔比舊瀏海**低**，選單列也比較**深**。SameOldMac 直接讀取 macOS 回報的選單列高度與安全區（鏡頭底部），一定蓋到動態島下緣。
- **瀏海形狀照舊機實拍比例**：寬約 37 mm、高約 6.4 mm（370 × 64 面板像素），下方圓角半徑約為高度的 0.35，上方接螢幕邊緣處的內凹弧約為高度的 0.17（依實拍照片逐像素量測，見 [對照圖](docs/notch-compare.png)）。依你的螢幕實體大小換算，不管哪種顯示解析度都一樣大。

## 功能

- **三種樣式**（加上「關閉」就是四種畫面）
  - **① 仿舊款瀏海（透明選單列）**（預設）：只在中間畫舊款瀏海，跟現在 macOS 的透明選單列搭配
  - **② 仿舊款瀏海＋半透明選單列**：再加上舊版 macOS（12–15）那種毛玻璃選單列，自動跟著深／淺色模式
  - **③ 全黑選單列**：整條選單列變黑，動態島完全消失
- **關閉背面 Apple 標誌發光**：舊款沒有發光標誌，這個最容易露餡。使用 [Apple 官方公布的方法](https://support.apple.com/en-us/149248)，需要輸入一次管理者密碼（由 macOS 原生視窗詢問，App 看不到密碼）
- **保留動態桌布**：會隨時間或深／淺色變化的 .heic 桌布處理後仍然會變
- **影片（空拍）桌布也能用**：這類桌布沒辦法改圖，SameOldMac 會讓桌布保持原樣，改在桌布正上方、所有視窗下方放一層點不到的「浮層」畫瀏海。也可以設定成一律用浮層
- **尊重你的桌布設定**：填滿／符合螢幕／延展都照原本效果
- **一鍵還原**：暫停或結束時換回原本的桌布，不會改動你的原始檔案
- **螢幕量測資料**：顯示選單列高度、鏡頭位置、黑色區域高度等數值，方便核對
- **可隱藏選單列圖示**：完全看不出有裝這個 App
- **可隱藏 macOS 27.3 的安全指示**：動態島裡那個藍色「堆疊＋游標」圖示和數字（說明見下方），可以從選單關閉或恢復
- 高度、瀏海寬度可微調；預設只處理內建螢幕；開機自動啟動；繁體中文／英文／日文介面

## 安裝

### 方法一：下載安裝檔

1. 到 [Releases](../../releases/latest) 下載 **SameOldMac.dmg**，打開後把 **SameOldMac** 拖到「應用程式」
2. 第一次開啟會被 macOS 擋下（沒有付費的 Apple 開發者簽章）：到 **系統設定 › 隱私權與安全性**，往下捲按「**強制打開**」
4. 右上角選單列出現 SameOldMac 圖示就開始運作

### 方法二：自己編譯

需要 macOS 13 以上，並先裝好開發工具（終端機執行一次 `xcode-select --install`）。

```bash
git clone https://github.com/lumitaketime/SameOldMac.git
cd SameOldMac
bash scripts/build-app.sh --install
```

## 使用

**點選單列圖示**打開快速面板：

- **隱藏動態島**：唯一需要的總開關，一開始就是開著的
- **樣式**：直接點縮圖切換：仿舊款瀏海／瀏海＋半透明／全黑選單列
- **關閉背面標誌燈**：一鍵關掉或打開背面發光的 Apple 標誌（需要輸入管理者密碼）
- **⚙ 設定**打開設定視窗；**結束**會把原本的桌布換回來

**設定視窗**

| 分頁 | 內容 |
|---|---|
| 一般 | 隱藏動態島・登入時自動啟動（第一次打開就會自動開啟）・也套用到外接螢幕・隱藏選單列圖示・語言（自動／繁體中文／English／日本語） |
| 外觀 | 樣式・高度（動態島邊緣露出來時調高 2～4 pt）・瀏海寬度（自動＝舊款實際寬度） |
| 低調 | 關閉背面 Apple 標誌發光・隱藏動態島裡的系統安全指示・檢查哪些 App 有這個權限 |
| 進階與關於 | 鎖定畫面也顯示瀏海・相容模式（只用浮層）・螢幕量測資料（可拷貝）・重新產生桌布・打開桌布資料夾・版本、作者與授權 |

如果隱藏了選單列圖示，從「應用程式」或 Spotlight 再打開一次 SameOldMac，面板就會出現。

## 還是可能露餡的地方

- **動態島展開時**：播音樂、AirDrop、來電等「即時動態」會讓動態島變大，那是系統畫在桌布之上的
- **仿舊款瀏海可能比舊機的瀏海略高**：寬度、圓角照舊機，但高度一定要蓋到新款比較低的鏡頭下緣
- **全螢幕 App、選單列自動隱藏**時看不到桌布；開啟「輔助使用 › 減少透明度」時選單列會變實心灰
- **影片桌布＋全黑選單列**：會改用浮層，但 macOS 可能仍依影片顏色把選單列文字設成深色；仿舊款瀏海的兩種樣式沒有這個問題
- 觸控螢幕、較輕的機身等硬體差異，軟體沒辦法處理 😉
- Apple 標誌的設定會套用到這台 Mac 的所有使用者帳號，轉移到新 Mac 時也會跟著過去

## 已知問題

- **鎖定畫面**：一般 App 畫不到鎖定畫面，所以 SameOldMac 用 macOS 未公開的方法，把瀏海放在鎖定畫面之上（設定 › 進階 ›「鎖定畫面也顯示瀏海」，預設開啟）。影片桌布、照片隨機播放、相容模式時也有效。重新開機後第一次登入的畫面 SameOldMac 還沒啟動，蓋不到。未來的 macOS 若改掉這個方法，這個選項會自動停用，此時請改用一般照片或動態（.heic）桌布，瀏海會直接合成在桌布上。
- **選單列的白色漸層**：新版 macOS 在淺色桌布上，會在選單列下方疊一層白色漸層讓文字好讀。這層蓋在桌布上面，所以合成進桌布的黑色會被染成灰色。SameOldMac 一律會把瀏海另外畫在最上層，所以瀏海可以維持純黑；但「全黑選單列」「半透明選單列」的底色在淺色桌布上仍可能偏灰，目前無解。
- **動態島的光暈蓋不住**：桌布是深色時，macOS 會在動態島外圍加一圈淡淡的藍色外框，讓它在暗背景上看得見。macOS 把它畫在所有 App 視窗之上，就算用 App 能用的最高層級，SameOldMac 的瀏海還是在它下面，也沒有設定可以關掉。動態島裡的即時動態同樣無法隱藏。
- **動態島裡出現藍色圖示和數字**：這是 macOS 27.3 為「**系統與 App 保護覆寫**」新增的透明度指示。有這個權限的 App（例如 Logi Options+、Hidden Bar）正在控制其他 App 時就會出現，點下去會列出這些 App。它畫在所有 App 之上，瀏海蓋不住。處理方式有兩種：
  1. **移除不需要的 App**：到「系統設定 › 隱私權與安全性 › 系統與 App 保護覆寫」把它們移掉（這些 App 可能會因此少掉部分功能）。
  2. **隱藏這個指示**：「設定 › 低調 › 隱藏動態島裡的系統安全指示」。使用網路上公開的方法，關閉內部功能旗標 `AX_TRANSPARENCY_INDICATOR`（`/Library/Preferences/FeatureFlags/Domain/TCC`），需要輸入管理者密碼並重新開機，把開關關掉就能還原。這不會撤銷任何權限，只是不再提醒你，所以請先檢查清單。這是非官方的內部設定，之後的 macOS 更新可能會改變或拿掉。
- **最上層瀏海比動態島寬**：靠近中間的選單列圖示如果剛好排到瀏海底下，會被蓋住。可用「瀏海寬度」調窄，或減少選單列圖示。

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

歡迎 Issue 和 Pull Request。每次 push 都會在 GitHub Actions 的 macOS 上自動編譯與測試；推送 `v` 開頭的 tag（例如 `v0.1.0`）會自動發佈 DMG 與 ZIP 到 Releases。

## 授權

由 [lumitaketime](https://github.com/lumitaketime) 製作，來自台灣 🇹🇼

- **程式碼**：[MIT 授權](LICENSE)
- **App 圖示、圖片與說明文件**：[創用CC 姓名標示 4.0](LICENSE-CC-BY.md)（請標示「SameOldMac，作者 lumitaketime」）
- 鎖定畫面瀏海的做法參考 [Lakr233/SkyLightWindow](https://github.com/Lakr233/SkyLightWindow)（MIT）
