import AppKit

/// 收納選單列圖示（跟 Hidden Bar 同樣的原理）：
/// 在 SameOldMac 圖示左邊放一條「│」分隔線。使用者按住 ⌘ 把想收起的圖示拖到分隔線左邊；
/// 收起時把分隔線撐到 10,000 pt 寬，左邊的圖示就被推到畫面外，也不會被 macOS 擠進動態島。
@MainActor
final class MenuBarTidy {
    private var separator: NSStatusItem?
    private var autoCollapse: Timer?
    private let settings = Settings.shared
    private let collapsedLength: CGFloat = 10_000

    private(set) var isCollapsed = false
    var isEnabled: Bool { separator != nil }

    /// 必須在 SameOldMac 的主圖示建立之後呼叫，分隔線才會出現在主圖示左邊
    func start() {
        if settings.tidyMenuBar { install() }
    }

    func setEnabled(_ on: Bool) {
        settings.tidyMenuBar = on
        if on { install() } else { uninstall() }
    }

    func toggle() {
        isCollapsed ? expand() : collapse()
    }

    func collapse() {
        guard let separator else { return }
        autoCollapse?.invalidate()
        separator.button?.image = nil
        separator.length = collapsedLength
        isCollapsed = true
    }

    /// 展開；15 秒後自動收起
    func expand() {
        guard let separator else { return }
        separator.length = NSStatusItem.variableLength
        separator.button?.image = Self.separatorImage()
        isCollapsed = false
        autoCollapse?.invalidate()
        let t = Timer(timeInterval: 15, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.collapse() }
        }
        RunLoop.main.add(t, forMode: .common)
        autoCollapse = t
    }

    private func install() {
        guard separator == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "SameOldMacTidySeparator"   // 記住使用者拖過的位置
        item.button?.image = Self.separatorImage()
        item.button?.setAccessibilityLabel("SameOldMac separator")
        separator = item
        collapse()
    }

    private func uninstall() {
        autoCollapse?.invalidate()
        if let separator { NSStatusBar.system.removeStatusItem(separator) }
        separator = nil
        isCollapsed = false
    }

    /// 細細的一條直線（template image，會自動配合深淺色選單列）
    private static func separatorImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 3.25, y: 1.5, width: 1.5, height: 13), xRadius: 0.75, yRadius: 0.75).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
