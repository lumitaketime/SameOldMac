import SwiftUI

/// 齒輪打開的設定視窗：一般／外觀／低調／進階與關於
struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView {
            GeneralPane(model: model)
                .tabItem { Label(L("一般", "General", ja: "一般"), systemImage: "gearshape") }
            AppearancePane(model: model)
                .tabItem { Label(L("外觀", "Appearance", ja: "外観"), systemImage: "rectangle.topthird.inset.filled") }
            LowKeyPane(model: model)
                .tabItem { Label(L("低調", "Low-key", ja: "控えめ"), systemImage: "eye.slash") }
            AdvancedPane(model: model)
                .tabItem { Label(L("進階與關於", "Advanced & About", ja: "詳細と情報"), systemImage: "info.circle") }
        }
        .padding(.top, 8)
        .frame(width: 540, height: 470)
        .id(model.language)
    }
}

// MARK: - 一般

private struct GeneralPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(L("隱藏動態島", "Hide Dynamic Island", ja: "Dynamic Island を隠す"), isOn: $model.enabled)
                Toggle(L("登入時自動啟動", "Launch at login", ja: "ログイン時に起動"), isOn: $model.launchAtLogin)
                Toggle(L("也套用到外接螢幕", "Also apply to external displays", ja: "外部ディスプレイにも適用"),
                       isOn: $model.includeExternal)
            }
            Section {
                Toggle(L("隱藏選單列圖示", "Hide the menu bar icon", ja: "メニューバーのアイコンを隠す"),
                       isOn: $model.hideMenuIcon)
            } footer: {
                Text(L("隱藏後 SameOldMac 仍在背景運作。要再打開設定，從「應用程式」或 Spotlight 再打開一次 SameOldMac 即可。",
                       "SameOldMac keeps running in the background. To get back here, open SameOldMac again from Applications or Spotlight.",
                       ja: "隠しても SameOldMac はバックグラウンドで動作します。設定に戻るには、「アプリケーション」または Spotlight からもう一度 SameOldMac を開いてください。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker(L("語言", "Language", ja: "言語"), selection: $model.language) {
                    ForEach(UILanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 外觀

private struct AppearancePane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section(L("樣式", "Style", ja: "スタイル")) {
                HStack(spacing: 14) {
                    Spacer()
                    ForEach(HideMode.allCases, id: \.self) { mode in
                        StyleCard(mode: mode, selected: model.mode == mode) { model.mode = mode }
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            Section {
                VStack(alignment: .leading) {
                    HStack {
                        Text(L("高度", "Height", ja: "高さ"))
                        Spacer()
                        Text(model.extraHeight == 0 ? L("自動", "Auto", ja: "自動")
                                                    : String(format: "%+.0f pt", model.extraHeight))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Slider(value: $model.extraHeight, in: -4...8, step: 1)
                }
                Toggle(L("瀏海寬度自動（舊款實際寬度）", "Automatic notch width (old notch's real width)",
                         ja: "ノッチの幅を自動（旧型の実寸）"), isOn: $model.autoWidth)
                    .disabled(!model.mode.drawsNotch)
                if !model.autoWidth && model.mode.drawsNotch {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(L("瀏海寬度", "Notch width", ja: "ノッチの幅"))
                            Spacer()
                            Text(String(format: "%.0f pt", model.notchWidth)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(value: $model.notchWidth, in: 140...300, step: 5)
                    }
                }
            } footer: {
                Text(L("動態島邊緣還露出來時，把高度調高 2～4 pt。",
                       "If an edge of the island still shows, raise the height by 2–4 pt.",
                       ja: "Dynamic Island の縁が見える場合は、高さを 2〜4 pt 上げてください。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 低調

private struct LowKeyPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(L("關閉背面 Apple 標誌發光", "Turn off the glowing Apple logo", ja: "背面の Apple ロゴの発光をオフ"),
                       isOn: $model.logoGlowOff)
            } footer: {
                Text(L("舊款 MacBook 沒有發光標誌。使用 Apple 官方公布的方法，需要輸入一次管理者密碼，會套用到這台 Mac 的所有使用者。",
                       "Old MacBooks don't have a glowing logo. Uses Apple's documented method; asks once for your admin password and applies to every user on this Mac.",
                       ja: "旧型の MacBook のロゴは光りません。Apple が公開している方法を使います。管理者パスワードが一度必要で、この Mac のすべてのユーザに適用されます。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(L("隱藏動態島裡的系統安全指示", "Hide the security indicator in the island",
                         ja: "Dynamic Island のセキュリティ表示を隠す"), isOn: $model.indicatorHidden)
                Button(L("檢查哪些 App 有這個權限…", "Review which apps have this permission…")) {
                    model.openPrivacySettings()
                }
            } footer: {
                Text(L("macOS 27.3 會在有 App 控制其他 App 時，於動態島顯示藍色圖示和數字。隱藏後權限仍然有效，只是不再提醒；建議先檢查清單。重新開機後生效。",
                       "macOS 27.3 shows a blue icon and a number in the island while an app is controlling other apps. Hiding it doesn't revoke any permission, it only stops the reminder, so review the list first. Takes effect after a restart.",
                       ja: "macOS 27.3 は、アプリがほかのアプリを操作しているとき Dynamic Island に青いアイコンと数字を表示します。隠しても権限は取り消されず、通知されなくなるだけなので、先に一覧を確認してください。再起動後に反映されます。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 進階與關於

private struct AdvancedPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(L("鎖定畫面也顯示瀏海", "Show the notch on the lock screen too",
                         ja: "ロック画面にもノッチを表示"), isOn: $model.lockScreen)
                    .disabled(!model.lockScreenSupported)
            } footer: {
                Text(model.lockScreenSupported
                     ? L("影片桌布、照片隨機播放、相容模式時，鎖定畫面也能蓋住動態島。使用 macOS 未公開的方法，若畫面異常請關閉。",
                         "Covers the Dynamic Island on the lock screen even with video wallpapers, shuffled photos or Compatibility mode. Uses an undocumented macOS method; turn it off if anything looks wrong.",
                         ja: "ビデオ壁紙・写真のシャッフル・互換モードでも、ロック画面の Dynamic Island を隠します。macOS の非公開の方法を使うため、表示がおかしいときはオフにしてください。")
                     : L("這個版本的 macOS 不支援。", "Not supported on this version of macOS.",
                         ja: "この macOS では使えません。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(L("相容模式（不改桌布，改用浮層）", "Compatibility mode (overlay, wallpaper untouched)",
                         ja: "互換モード（壁紙を変えずにオーバーレイ）"), isOn: $model.compatibilityMode)
            } footer: {
                Text(L("影片桌布會自動使用浮層。若一般桌布顯示不正常再打開。",
                       "Video wallpapers use the overlay automatically. Turn this on only if a regular wallpaper looks wrong.",
                       ja: "ビデオ壁紙では自動的にオーバーレイを使います。通常の壁紙で表示がおかしいときだけオンにしてください。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("螢幕量測資料", "Display measurements", ja: "ディスプレイの計測値")) {
                ScrollView {
                    Text(model.report).font(.system(size: 10.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 96)
                HStack {
                    Button(model.reportCopied ? L("已拷貝", "Copied", ja: "コピーしました") : L("拷貝", "Copy", ja: "コピー")) {
                        model.copyReport()
                    }
                    Button(L("重新產生桌布", "Regenerate", ja: "壁紙を再生成")) { model.regenerate() }
                    Button(L("打開桌布資料夾", "Open wallpaper folder", ja: "壁紙フォルダを開く")) { model.openGeneratedFolder() }
                }
            }
            Section(L("關於", "About", ja: "情報")) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SameOldMac \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                            .font(.headline)
                        HStack(spacing: 4) {
                            Text(L("製作：", "Made by", ja: "制作："))
                            Link("lumitaketime", destination: authorURL)
                            Text(L("・來自台灣 🇹🇼", "in Taiwan 🇹🇼", ja: "（台湾）🇹🇼"))
                        }
                        .font(.caption)
                        HStack(spacing: 4) {
                            Link(L("程式碼：MIT", "Code: MIT", ja: "コード：MIT"),
                                 destination: URL(string: "https://github.com/lumitaketime/SameOldMac/blob/main/LICENSE")!)
                            Text("·")
                            Link(L("圖示與文件：CC BY 4.0", "Icon & docs: CC BY 4.0", ja: "アイコンと文書：CC BY 4.0"),
                                 destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                            Text("·")
                            Link("GitHub", destination: projectURL)
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.updateReport() }
    }
}
