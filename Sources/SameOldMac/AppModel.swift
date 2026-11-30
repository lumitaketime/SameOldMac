import AppKit
import ServiceManagement

/// 快速面板與設定視窗共用的狀態。每個欄位改了就存檔並套用。
@MainActor
final class AppModel: ObservableObject {
    let manager: WallpaperManager
    private let settings = Settings.shared
    private var pendingRefresh: DispatchWorkItem?
    private var reverting = false

    /// 隱藏／顯示 SameOldMac 自己的選單列圖示（由 AppDelegate 處理）
    var onMenuIconVisibilityChange: ((Bool) -> Void)?
    /// 管理者指令失敗時顯示錯誤
    var onError: ((String, String) -> Void)?

    // MARK: - 主要

    /// 總開關：隱藏動態島
    @Published var enabled: Bool {
        didSet {
            settings.enabled = enabled
            if enabled { manager.forceRefresh() } else { manager.restoreAll() }
            refreshStatusSoon()
        }
    }

    @Published var mode: HideMode {
        didSet { settings.mode = mode; applySoon() }
    }

    @Published private(set) var status = ""

    // MARK: - 外觀

    /// 高度微調（pt）
    @Published var extraHeight: Double {
        didSet { settings.extraHeight = extraHeight; applySoon() }
    }

    /// 瀏海寬度自動（舊款實體寬度）
    @Published var autoWidth: Bool {
        didSet {
            if autoWidth { notchWidth = 0 } else if notchWidth == 0 { notchWidth = 200 }
        }
    }

    /// 手動瀏海寬度（pt），0 = 自動
    @Published var notchWidth: Double {
        didSet { settings.notchWidth = notchWidth; applySoon() }
    }

    // MARK: - 一般

    @Published var launchAtLogin: Bool {
        didSet {
            guard !reverting else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                revert { self.launchAtLogin = !self.launchAtLogin }
                onError?(L("無法設定登入時啟動", "Couldn't change the login item"),
                         L("請先把 SameOldMac.app 移到「應用程式」資料夾再試一次。\n\n",
                           "Move SameOldMac.app into /Applications and try again.\n\n") + error.localizedDescription)
            }
        }
    }

    @Published var includeExternal: Bool {
        didSet { settings.includeExternal = includeExternal; manager.forceRefresh() }
    }

    @Published var hideMenuIcon: Bool {
        didSet {
            settings.hideMenuIcon = hideMenuIcon
            onMenuIconVisibilityChange?(!hideMenuIcon)
        }
    }

    @Published var language: UILanguage {
        didSet { UILanguage.current = language; refreshStatusSoon() }
    }

    // MARK: - 低調（需要管理者密碼）

    /// 關閉背面 Apple 標誌發光
    @Published var logoGlowOff: Bool {
        didSet {
            guard !reverting else { return }
            run(LogoLight.setGlow(off: self.logoGlowOff),
                failTitle: L("無法變更 Apple 標誌發光", "Couldn't change the Apple logo light")) { ok in
                if ok { self.settings.logoGlowOff = self.logoGlowOff } else { self.revert { self.logoGlowOff.toggle() } }
            }
        }
    }

    /// 隱藏 macOS 27.3 的系統安全指示（重新開機後生效）
    @Published var indicatorHidden: Bool {
        didSet {
            guard !reverting else { return }
            run(TransparencyIndicator.setHidden(self.indicatorHidden),
                failTitle: L("無法變更系統安全指示", "Couldn't change the security indicator")) { ok in
                if ok { self.settings.indicatorHidden = self.indicatorHidden } else { self.revert { self.indicatorHidden.toggle() } }
            }
        }
    }

    // MARK: - 進階

    /// 相容模式：一律用浮層，不改桌布
    @Published var compatibilityMode: Bool {
        didSet { settings.alwaysOverlay = compatibilityMode; manager.forceRefresh() }
    }

    /// 鎖定畫面也蓋住動態島
    @Published var lockScreen: Bool {
        didSet { settings.lockScreen = lockScreen; manager.forceRefresh(); refreshStatusSoon() }
    }

    var lockScreenSupported: Bool { SkyLight.shared.available }

    init(manager: WallpaperManager) {
        self.manager = manager
        let s = Settings.shared
        enabled = s.enabled
        mode = s.mode
        extraHeight = s.extraHeight
        notchWidth = s.notchWidth
        autoWidth = s.notchWidth == 0
        launchAtLogin = SMAppService.mainApp.status == .enabled
        includeExternal = s.includeExternal
        hideMenuIcon = s.hideMenuIcon
        language = UILanguage.current
        logoGlowOff = s.logoGlowOff ?? false
        indicatorHidden = s.indicatorHidden ?? false
        compatibilityMode = s.alwaysOverlay
        lockScreen = s.lockScreen
    }

    // MARK: - 動作

    func refreshStatus() {
        status = manager.statusText
        // 系統設定裡改過的話，同步回來
        let login = SMAppService.mainApp.status == .enabled
        if login != launchAtLogin { revert { self.launchAtLogin = login } }
    }

    /// 進階頁的量測資料（不用 SwiftUI 的 State macro：只裝 Command Line Tools 的 Mac 沒有 macro 外掛，會編譯失敗）
    @Published private(set) var report = ""
    @Published private(set) var reportCopied = false

    func updateReport() {
        report = diagnostics
        reportCopied = false
    }

    func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        reportCopied = true
    }

    var diagnostics: String {
        NSScreen.screens.map { $0.diagnostics }.joined(separator: "\n\n")
            + "\n\n" + manager.wallpaperReport
    }

    func regenerate() { manager.forceRefresh(); refreshStatusSoon() }

    func openGeneratedFolder() {
        try? FileManager.default.createDirectory(at: manager.outputDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(manager.outputDir)
    }

    func openPrivacySettings() { NSWorkspace.shared.open(TransparencyIndicator.settingsURL) }

    /// 第一次啟動：在「應用程式」資料夾裡就自動打開「登入時啟動」
    func firstRunSetup() {
        guard !settings.firstRunDone else { return }
        settings.firstRunDone = true
        if Bundle.main.bundlePath.hasPrefix("/Applications"), !launchAtLogin {
            launchAtLogin = true
        }
    }

    // MARK: - 小工具

    /// 拖拉滑桿時不要每一格都重畫桌布：停 0.4 秒再套用
    private func applySoon() {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.manager.forceRefresh()
                self?.refreshStatusSoon()
            }
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func refreshStatusSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            Task { @MainActor in self?.refreshStatus() }
        }
    }

    private func revert(_ change: () -> Void) {
        reverting = true
        change()
        reverting = false
    }

    /// 等開關動畫跑完再跳出管理者密碼視窗
    private func run(_ action: @autoclosure @escaping () -> LogoLight.Outcome, failTitle: String,
                     completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            Task { @MainActor in
                NSApp.activate(ignoringOtherApps: true)
                switch action() {
                case .done: completion(true)
                case .cancelled: completion(false)
                case .failed(let message):
                    completion(false)
                    self.onError?(failTitle, message)
                }
            }
        }
    }
}
