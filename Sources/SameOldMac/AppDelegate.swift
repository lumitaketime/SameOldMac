import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let manager = WallpaperManager()
    private let settings = Settings.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.makeStatusIcon()
        statusItem.button?.setAccessibilityLabel("SameOldMac")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = !settings.hideMenuIcon

        manager.start()
    }

    /// 選單列圖示：一個有瀏海的小螢幕（template image，會自動配合深淺色選單列）
    private static func makeStatusIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            let screen = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 2.75, width: 16.5, height: 10.5),
                                      xRadius: 2.5, yRadius: 2.5)
            screen.lineWidth = 1.5
            NSColor.black.setStroke()
            screen.stroke()
            // 瀏海：從螢幕上緣垂下來
            let notch = NSBezierPath(roundedRect: NSRect(x: 7, y: 9.5, width: 6, height: 4.5), xRadius: 1.3, yRadius: 1.3)
            NSColor.black.setFill()
            notch.fill()
            NSBezierPath(rect: NSRect(x: 7, y: 12, width: 6, height: 2)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// 圖示隱藏時，從「應用程式」或 Spotlight 再打開一次 SameOldMac → 圖示重新出現並打開選單
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if settings.hideMenuIcon || !statusItem.isVisible {
            settings.hideMenuIcon = false
            statusItem.isVisible = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            Task { @MainActor in self?.statusItem.button?.performClick(nil) }
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if settings.restoreOnQuit { manager.restoreAll() }
    }

    // MARK: - 選單（每次打開時重建，狀態永遠是最新的）

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: manager.statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(item(L("偽裝成舊款（隱藏動態島）", "Disguise as old Mac (hide Dynamic Island)"),
                          #selector(toggleEnabled), key: "e", on: settings.enabled))

        // 樣式
        let modeMenu = NSMenu()
        for mode in HideMode.allCases {
            let it = item(mode.title, #selector(selectMode(_:)), on: settings.mode == mode)
            it.representedObject = mode.rawValue
            modeMenu.addItem(it)
        }
        menu.addItem(submenu(L("樣式", "Style"), modeMenu))

        // 高度微調
        let heightMenu = NSMenu()
        for v in [-4.0, -2.0, 0.0, 2.0, 4.0, 6.0, 8.0] {
            let title = v == 0 ? L("自動（選單列高度）", "Auto (menu bar height)")
                               : String(format: "%+.0f pt", v)
            let it = item(title, #selector(selectHeight(_:)), on: settings.extraHeight == v)
            it.representedObject = v
            heightMenu.addItem(it)
        }
        menu.addItem(submenu(L("高度微調", "Height adjustment"), heightMenu))

        // 瀏海寬度（只在仿舊款瀏海樣式有意義）
        let widthMenu = NSMenu()
        for v in [0.0, 160, 180, 200, 220, 240, 280] {
            let title = v == 0 ? L("自動（舊款瀏海實體寬度）", "Auto (old notch's physical width)")
                               : String(format: "%.0f pt", v)
            let it = item(title, #selector(selectWidth(_:)), on: settings.notchWidth == v)
            it.representedObject = v
            widthMenu.addItem(it)
        }
        let widthItem = submenu(L("瀏海寬度", "Notch width"), widthMenu)
        widthItem.isEnabled = settings.mode.drawsNotch
        menu.addItem(widthItem)

        // 背面發光 Apple 標誌
        let logoMenu = NSMenu()
        let proled = NSScreen.screens.contains { $0.looksLikePROLED }
        if !proled {
            let note = NSMenuItem(title: L("（沒偵測到 PROLED 機型，可能沒有作用）",
                                           "(No PROLED display detected – may have no effect)"),
                                  action: nil, keyEquivalent: "")
            note.isEnabled = false
            logoMenu.addItem(note)
        }
        logoMenu.addItem(item(L("關閉發光（舊機沒有發光）", "Turn glow off (old Macs don't glow)"),
                              #selector(logoOff), on: settings.logoGlowOff == true))
        logoMenu.addItem(item(L("恢復預設（隨螢幕亮度發光）", "Restore default (glows with brightness)"),
                              #selector(logoDefault), on: settings.logoGlowOff == false))
        menu.addItem(submenu(L("背面 Apple 標誌", "Rear Apple logo"), logoMenu))

        // macOS 27.3 的安全指示（動態島裡的藍色圖示＋數字）
        let indMenu = NSMenu()
        indMenu.addItem(item(L("隱藏指示（重新開機後生效）…", "Hide the indicator (after restart)…"),
                             #selector(hideIndicator), on: settings.indicatorHidden == true))
        indMenu.addItem(item(L("恢復顯示（重新開機後生效）", "Show it again (after restart)"),
                             #selector(showIndicator), on: settings.indicatorHidden == false))
        indMenu.addItem(.separator())
        indMenu.addItem(item(L("檢查哪些 App 有這個權限…", "Review which apps have this permission…"),
                             #selector(openPrivacySettings)))
        menu.addItem(submenu(L("系統安全指示（動態島裡的數字）", "Security indicator (number in the island)"), indMenu))

        menu.addItem(.separator())
        menu.addItem(item(L("也套用到外接螢幕", "Also apply to external displays"),
                          #selector(toggleExternal), on: settings.includeExternal))
        menu.addItem(item(L("結束時還原原本的桌布", "Restore original wallpaper on quit"),
                          #selector(toggleRestoreOnQuit), on: settings.restoreOnQuit))
        let onTop = item(L("瀏海蓋在最上層（蓋過漸層與動態島光暈）", "Notch on top (covers the menu bar gradient and island glow)"),
                         #selector(toggleNotchOnTop), on: settings.notchOnTop)
        onTop.isEnabled = settings.mode.drawsNotch
        menu.addItem(onTop)
        menu.addItem(item(L("一律用浮層（不改桌布）", "Always use overlay (keep wallpaper as is)"),
                          #selector(toggleOverlay), on: settings.alwaysOverlay))
        menu.addItem(item(L("隱藏 SameOldMac 圖示…", "Hide SameOldMac's icon…"), #selector(hideIcon)))
        menu.addItem(item(L("登入時自動啟動", "Launch at login"),
                          #selector(toggleLaunchAtLogin), on: SMAppService.mainApp.status == .enabled))

        // 介面語言（標題固定雙語，切錯語言也找得回來）
        let langMenu = NSMenu()
        for lang in UILanguage.allCases {
            let it = item(lang.title, #selector(selectLanguage(_:)), on: UILanguage.current == lang)
            it.representedObject = lang.rawValue
            langMenu.addItem(it)
        }
        menu.addItem(submenu("Language · 語言 · 言語", langMenu))

        menu.addItem(.separator())
        menu.addItem(item(L("立即重新整理", "Refresh now"), #selector(refreshNow), key: "r"))
        menu.addItem(item(L("螢幕量測資料…", "Display measurements…"), #selector(showDiagnostics)))
        menu.addItem(item(L("開啟產生的桌布資料夾", "Show generated wallpapers"), #selector(openFolder)))
        menu.addItem(item(L("專案網頁（GitHub）", "Project page (GitHub)"), #selector(openProject)))
        menu.addItem(item(L("關於 SameOldMac", "About SameOldMac"), #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(item(L("結束 SameOldMac", "Quit SameOldMac"), #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", on: Bool = false) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        it.state = on ? .on : .off
        return it
    }

    private func submenu(_ title: String, _ sub: NSMenu) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.submenu = sub
        return it
    }

    // MARK: - 動作

    @objc private func toggleEnabled() {
        settings.enabled.toggle()
        if settings.enabled { manager.forceRefresh() } else { manager.restoreAll() }
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = HideMode(rawValue: raw) else { return }
        settings.mode = mode
        manager.forceRefresh()
    }

    @objc private func selectHeight(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        settings.extraHeight = v
        manager.forceRefresh()
    }

    @objc private func selectWidth(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        settings.notchWidth = v
        manager.forceRefresh()
    }

    @objc private func toggleExternal() {
        settings.includeExternal.toggle()
        manager.forceRefresh()
    }

    @objc private func toggleRestoreOnQuit() {
        settings.restoreOnQuit.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            showAlert(L("無法設定登入時啟動", "Couldn't change the login item"),
                      L("請先把 SameOldMac.app 移到「應用程式」資料夾再試一次。\n\n",
                        "Move SameOldMac.app into /Applications and try again.\n\n") + error.localizedDescription)
        }
    }

    @objc private func hideIcon() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("隱藏 SameOldMac 的選單列圖示？", "Hide the SameOldMac menu bar icon?")
        alert.informativeText = L(
            "隱藏後 SameOldMac 仍會在背景繼續運作。\n\n要再叫出設定：到「應用程式」資料夾（或用 Spotlight 搜尋）再打開一次 SameOldMac，圖示就會出現並打開選單。",
            "SameOldMac keeps running in the background.\n\nTo get the settings back, open SameOldMac again from Applications (or Spotlight); the icon reappears with its menu open.")
        alert.addButton(withTitle: L("隱藏", "Hide"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        settings.hideMenuIcon = true
        statusItem.isVisible = false
    }

    @objc private func hideIndicator() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("隱藏「系統與 App 保護覆寫」指示？", "Hide the System & App Protection Override indicator?")
        alert.informativeText = L(
            "這個藍色圖示是 macOS 用來提醒你：有 App 正在控制其他 App。隱藏後，這些 App 的權限仍然有效，只是不會再顯示提示。\n\n建議先檢查清單，只留下你信任的 App。設定在重新開機後生效，之後隨時可以恢復。",
            "macOS shows this blue icon to tell you that an app is controlling other apps. Hiding it doesn't revoke any permission; you just won't see the reminder.\n\nReview the list first and keep only apps you trust. The change takes effect after a restart, and you can undo it any time.")
        alert.addButton(withTitle: L("隱藏", "Hide"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        alert.addButton(withTitle: L("先檢查清單", "Review the list first"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: setIndicator(hidden: true)
        case .alertThirdButtonReturn: openPrivacySettings()
        default: break
        }
    }

    @objc private func showIndicator() { setIndicator(hidden: false) }

    @objc private func openPrivacySettings() { NSWorkspace.shared.open(TransparencyIndicator.settingsURL) }

    private func setIndicator(hidden: Bool) {
        switch TransparencyIndicator.setHidden(hidden) {
        case .done:
            settings.indicatorHidden = hidden
            showAlert(L("已完成，重新開機後生效", "Done. Restart your Mac to apply it."),
                      hidden ? L("重新開機後，動態島裡的藍色圖示和數字就不會再出現。",
                                 "After a restart the blue icon and number won't appear in the island.")
                             : L("重新開機後，指示會恢復顯示。", "After a restart the indicator will be back."))
        case .cancelled:
            break
        case .failed(let message):
            showAlert(L("無法變更系統安全指示", "Couldn't change the security indicator"), message)
        }
    }

    @objc private func logoOff() { setLogo(off: true) }
    @objc private func logoDefault() { setLogo(off: false) }

    private func setLogo(off: Bool) {
        switch LogoLight.setGlow(off: off) {
        case .done:
            settings.logoGlowOff = off
        case .cancelled:
            break
        case .failed(let message):
            showAlert(L("無法變更 Apple 標誌發光", "Couldn't change the Apple logo light"), message)
        }
    }

    @objc private func showDiagnostics() {
        let text = NSScreen.screens.map { $0.diagnostics }.joined(separator: "\n\n")
            + "\n\n" + L("高度微調：", "Height adjustment: ") + String(format: "%+.0f pt", settings.extraHeight)
            + "\n" + L("樣式：", "Style: ") + settings.mode.title
            + "\n\n" + manager.wallpaperReport
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("螢幕量測資料", "Display measurements")
        alert.informativeText = text
        alert.addButton(withTitle: L("拷貝", "Copy"))
        alert.addButton(withTitle: L("關閉", "Close"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }


    @objc private func toggleNotchOnTop() {
        settings.notchOnTop.toggle()
        manager.forceRefresh()
    }

    @objc private func toggleOverlay() {
        settings.alwaysOverlay.toggle()
        manager.forceRefresh()
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let lang = UILanguage(rawValue: raw) else { return }
        UILanguage.current = lang
    }

    /// 關於（版權）頁
    @objc private func showAbout() {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 4
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center,
        ]
        func text(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: base) }
        func link(_ s: String, _ url: URL) -> NSAttributedString {
            var a = base
            a[.link] = url
            return NSAttributedString(string: s, attributes: a)
        }

        let credits = NSMutableAttributedString()
        credits.append(text(L("把新的 MacBook Pro 偽裝成舊款\n\n", "Make your new MacBook Pro look like the old one\n\n")))
        credits.append(text(L("製作：", "Made by ")))
        credits.append(link("lumitaketime", authorURL))
        credits.append(text(L("　來自台灣 🇹🇼\n", " in Taiwan 🇹🇼\n")))
        credits.append(text(L("程式碼：", "Code: ")))
        credits.append(link("MIT License", URL(string: "https://github.com/lumitaketime/SameOldMac/blob/main/LICENSE")!))
        credits.append(text(L("　圖示與文件：", " · Icon & docs: ")))
        credits.append(link(L("創用CC 姓名標示 4.0", "CC BY 4.0"), URL(string: "https://creativecommons.org/licenses/by/4.0/")!))
        credits.append(text("\n"))
        credits.append(link("github.com/lumitaketime/SameOldMac", projectURL))

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "SameOldMac",
            .credits: credits,
        ])
    }

    @objc private func refreshNow() { manager.forceRefresh() }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: manager.outputDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(manager.outputDir)
    }

    @objc private func openProject() { NSWorkspace.shared.open(projectURL) }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
