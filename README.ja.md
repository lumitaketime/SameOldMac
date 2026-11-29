<p align="center">
  <img src="Resources/AppIcon-1024.png" width="160" alt="SameOldMac アイコン">
</p>

<h1 align="center">SameOldMac</h1>

<p align="center">
  <b>新しい PROLED MacBook Pro を買ったけれど、前の Mac のように見せたい方へ。</b><br>
  SameOldMac は、壁紙に旧型 MacBook Pro のノッチ（または黒いメニューバー）を描いて Dynamic Island を隠し、<br>
  背面で光る Apple ロゴもオフにできます。
</p>

<p align="center">
  <a href="../../releases/latest">ダウンロード</a> ·
  <a href="README.md">English</a> ·
  <a href="README.zh-TW.md">繁體中文</a> ·
  台湾の <a href="https://github.com/lumitaketime">lumitaketime</a> が制作 🇹🇼
</p>

![プレビュー](docs/preview-en.png)

## 作った理由

今世代の MacBook Pro は素晴らしく、ついに薄く軽くなりました。でも、カフェで背面の光る Apple ロゴを周りの人に見られたり、オフィスで同僚に画面の Dynamic Island に気づかれたりするのは避けたかったのです。

そこで、新しい Mac を前の Mac のように見せる SameOldMac を作りました。同じように新しい Mac を控えめに使いたい方と共有します。

— [lumitaketime](https://github.com/lumitaketime)（台湾）

## 主な機能

- **3 つのスタイル**
  - **① 旧型ノッチ（透明なメニューバー）**（標準）：現在の macOS の透明なメニューバーに合わせたスタイル
  - **② 旧型ノッチ＋半透明メニューバー**：macOS 12〜15 のすりガラス風メニューバー。ライト／ダークモードに追従
  - **③ 黒いメニューバー**：メニューバー全体を黒くして Dynamic Island を消します
- **背面の Apple ロゴの発光をオフ**：[Apple が公開している方法](https://support.apple.com/en-us/149248)を使います。管理者パスワードは macOS が尋ね、アプリからは見えません
- **ダイナミック壁紙もそのまま**：時間帯やライト／ダークで変わる HEIC 壁紙は、処理後も変化し続けます
- **ビデオ（空撮）壁紙にも対応**：ビデオ壁紙は加工できないため、壁紙には触れず、壁紙のすぐ上・すべてのウインドウの下にクリックできない「オーバーレイ」を置いてノッチを描きます。常にオーバーレイを使う設定もあります
- **ワンクリックで元に戻す**：一時停止や終了時に元の壁紙に戻します。元のファイルは変更しません
- **メニューバーのアイコンを隠せる**：アプリを入れていることが分かりません
- 高さ・ノッチ幅の微調整、ログイン時に起動、日本語／英語／繁体字中国語に対応

ノッチは旧型 14／16 インチと同じ約 37 × 6.4 mm で、角の丸みも実物の写真から測りました。高さは macOS が報告するメニューバーの高さとカメラ下端から決めるので、カメラ位置が低くなった PROLED モデルでも確実に隠れます。

## インストール

1. [Releases](../../releases/latest) から **SameOldMac.dmg** をダウンロードし、開いて **SameOldMac** を「アプリケーション」にドラッグします。
2. 初回起動時、Apple の有料開発者署名がないため macOS がブロックします。**システム設定 › プライバシーとセキュリティ** を下までスクロールし、「**このまま開く**」をクリックしてください。
3. メニューバーにノッチ付き画面の小さなアイコンが表示されれば動作中です。

ソースからビルドする場合（macOS 13 以降、Xcode Command Line Tools が必要）：

```bash
git clone https://github.com/lumitaketime/SameOldMac.git
cd SameOldMac
bash scripts/build-app.sh --install
```

## 気づかれる可能性があるところ

- **Dynamic Island が広がったとき**：音楽や AirDrop、着信などのライブアクティビティは壁紙の上に表示されます
- **ノッチが旧型より少し高くなる場合があります**：幅と角は同じですが、低い位置にあるカメラを隠す必要があるためです
- **フルスクリーンのアプリ、メニューバーの自動非表示、「透明度を下げる」** では効果がありません
- **ビデオ壁紙で黒いメニューバー**を使うと、明るい映像の場合 macOS がメニューバーの文字を暗くすることがあります。旧型ノッチのスタイルでは起きません
- タッチスクリーンや軽くなった本体などのハードウェアの違い 😉

## ライセンス

台湾の [lumitaketime](https://github.com/lumitaketime) が制作 🇹🇼

- **ソースコード**：[MIT License](LICENSE)
- **アイコン、画像、ドキュメント**：[CC BY 4.0](LICENSE-CC-BY.md)（表記：*SameOldMac by lumitaketime*）
