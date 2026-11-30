import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let manager = WallpaperManager()
    private lazy var model = AppModel(manager: manager)
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private let settings = Settings.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 選單列圖示：點一下打開快速面板
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Self.makeStatusIcon()
            button.setAccessibilityLabel("SameOldMac")
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.isVisible = !settings.hideMenuIcon

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: QuickPanel(
            model: model,
            openSettings: { [weak self] in self?.openSettings() },
            quit: { NSApp.terminate(nil) }
        ))

        model.onMenuIconVisibilityChange = { [weak self] visible in self?.statusItem.isVisible = visible }
        model.onError = { [weak self] title, message in self?.showAlert(title, message) }

        manager.start()

        // 第一次啟動：自動開啟「登入時啟動」，並打開面板讓使用者看到在哪裡
        if !settings.firstRunDone {
            model.firstRunSetup()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                Task { @MainActor in self?.showPopover() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.restoreAll()   // 結束時一律換回原本的桌布
    }

    /// 圖示被隱藏時，從「應用程式」或 Spotlight 再打開一次 → 圖示回來並打開面板
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if settings.hideMenuIcon || !statusItem.isVisible {
            model.hideMenuIcon = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            Task { @MainActor in self?.showPopover() }
        }
        return false
    }

    // MARK: - 快速面板

    @objc private func togglePopover(_ sender: Any?) {
        popover.isShown ? popover.performClose(sender) : showPopover()
    }

    private func showPopover() {
        guard let button = statusItem.button, statusItem.isVisible else { openSettings(); return }
        model.refreshStatus()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    // MARK: - 設定視窗

    private func openSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = L("SameOldMac 設定", "SameOldMac Settings", ja: "SameOldMac 設定")
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.title = L("SameOldMac 設定", "SameOldMac Settings", ja: "SameOldMac 設定")
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 小工具

    /// 選單列圖示：一個有瀏海的小螢幕（template image，會自動配合深淺色選單列）
    private static func makeStatusIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            let screen = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 2.75, width: 16.5, height: 10.5),
                                      xRadius: 2.5, yRadius: 2.5)
            screen.lineWidth = 1.5
            NSColor.black.setStroke()
            screen.stroke()
            let notch = NSBezierPath(roundedRect: NSRect(x: 7, y: 9.5, width: 6, height: 4.5), xRadius: 1.3, yRadius: 1.3)
            NSColor.black.setFill()
            notch.fill()
            NSBezierPath(rect: NSRect(x: 7, y: 12, width: 6, height: 2)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private func showAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
