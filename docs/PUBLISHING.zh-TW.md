# 上傳到 GitHub 並發佈第一版（給第一次用的人）

## 1. 帳號名稱

專案裡的網址已經設成 `lumitaketime`。如果要換帳號，全專案搜尋 `lumitaketime` 取代即可（`README.md`、`Sources/SameOldMac/Settings.swift`）。

## 2. 先在自己的 Mac 上跑跑看

```bash
cd ~/Downloads/SameOldMac
bash scripts/build-app.sh --install
```

右上角出現圖示、選單列變黑，就代表成功。

## 3. 建立 GitHub 專案並上傳

最簡單：安裝 [GitHub Desktop](https://desktop.github.com) →「File › Add Local Repository」選 SameOldMac 資料夾 →「Publish repository」，記得取消勾選「Keep this code private」。

或用終端機（需先安裝 `gh`：`brew install gh`，再 `gh auth login`）：

```bash
cd SameOldMac
git init
git add .
git commit -m "First release"
gh repo create SameOldMac --public --source=. --push
```

上傳後，GitHub 的「Actions」分頁會自動在 macOS 上編譯並測試，綠色勾勾＝成功。

## 4. 發佈第一版

```bash
git tag v0.1.0
git push origin v0.1.0
```

幾分鐘後「Releases」就會出現 `SameOldMac.zip`，別人可以直接下載使用。
之後每次改完程式，改個版本號再打一次 tag（`v0.1.1`、`v0.2.0`…）就好。
