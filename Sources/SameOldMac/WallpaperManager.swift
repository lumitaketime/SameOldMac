import AppKit
import CryptoKit

/// 監看每個螢幕的桌布：一旦不是我們產生的版本，就自動合成一張加了黑色遮罩的新桌布並套用。
@MainActor
final class WallpaperManager {
    private let ws = NSWorkspace.shared
    private let fm = FileManager.default
    private let settings = Settings.shared
    private let renderQueue = DispatchQueue(label: "SameOldMac.render", qos: .userInitiated)

    private var inFlight = Set<String>()        // 正在合成中的檔名
    private var failed = [String: String]()     // 合成失敗的檔名 → 錯誤訊息（避免每 2 秒重試）
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private(set) var lastError: String?
    let overlay = OverlayController()
    /// 每個螢幕目前用哪種方式遮蔽（給量測資料顯示）
    private(set) var methodByDisplay: [CGDirectDisplayID: String] = [:]

    let outputDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SameOldMac/Generated", isDirectory: true)
    }()

    // MARK: - 啟動

    func start() {
        try? fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        pruneOldFiles()

        // 切換桌面空間、喚醒、螢幕接上/拔掉時立刻檢查
        let wsc = ws.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidWakeNotification] {
            observers.append(wsc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshSoon() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshSoon() }
        })

        // 深淺色模式切換時，重畫半透明選單列
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshSoon() }
        })

        // 鎖定／解鎖時立刻更新鎖定畫面上的瀏海
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }

        // macOS 沒有「桌布已變更」的公開通知，所以每 2 秒輕量檢查一次（只比對路徑，不讀圖）
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        refresh()
    }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// 使用者按「立即重新整理」時：清掉失敗紀錄再跑一次
    func forceRefresh() {
        failed.removeAll()
        lastError = nil
        refresh()
    }

    // MARK: - 主流程

    func refresh() {
        overlay.prune(keeping: Set(NSScreen.screens.map { $0.displayID }))
        guard settings.enabled else {
            restore(screens: NSScreen.screens)
            overlay.hideAll()
            methodByDisplay.removeAll()
            return
        }
        let targets = NSScreen.screens.filter { settings.includeExternal || $0.isBuiltIn }
        if !settings.includeExternal {
            let others = NSScreen.screens.filter { !$0.isBuiltIn }
            restore(screens: others)
            for s in others { overlay.hide(s.displayID); methodByDisplay[s.displayID] = nil }
        }
        for screen in targets {
            process(screen)
            updateTopNotch(screen)
        }
        if !settings.includeExternal {
            for s in NSScreen.screens where !s.isBuiltIn { overlay.hideTop(s.displayID); overlay.hideLock(s.displayID) }
        }
    }

    /// 仿瀏海樣式＋「瀏海蓋在最上層」：在選單列與動態島之上再畫一次瀏海，
    /// 避免 macOS 的選單列白色漸層把黑色瀏海變灰，也蓋住動態島在深色桌布上的光暈。
    private func updateTopNotch(_ screen: NSScreen) {
        let dummy = OriginalInfo(path: "", options: [:])
        var spec = RenderSpec.make(for: screen, original: dummy, settings: settings)
        spec.notch.height += 2      // 多蓋一點，連光暈一起
        spec.notch.width += 4

        // 鎖定畫面：桌布合成和一般浮層都到不了（影片桌布、照片隨機播放、相容模式時會露出動態島），
        // 所以另外放一個在鎖定畫面之上的瀏海。仿瀏海樣式一直顯示；全黑選單列只在鎖定時顯示瀏海。
        let wantsLock = settings.lockScreen && screen.isBuiltIn && SkyLight.shared.available
            && (settings.mode.drawsNotch || SkyLight.screenIsLocked)
        if wantsLock { overlay.showLock(on: screen, spec: spec) } else { overlay.hideLock(screen.displayID) }

        guard settings.mode.drawsNotch else {
            overlay.hideTop(screen.displayID)
            return
        }
        overlay.showTop(on: screen, spec: spec)
    }

    private func isGenerated(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(outputDir.standardizedFileURL.path)
    }

    private func process(_ screen: NSScreen) {
        guard let current = ws.desktopImageURL(for: screen) else { return }
        let currentIsOurs = isGenerated(current)

        // 影片桌布，或使用者選了「一律用浮層」→ 桌布不動，改用浮層
        if settings.alwaysOverlay || (!currentIsOurs && Self.isVideoWallpaper(current)) {
            if currentIsOurs { restore(screens: [screen]) }
            let dummy = OriginalInfo(path: current.path, options: [:])
            overlay.show(on: screen, spec: RenderSpec.make(for: screen, original: dummy, settings: settings))
            methodByDisplay[screen.displayID] = "overlay"
            lastError = nil
            return
        }
        overlay.hide(screen.displayID)
        methodByDisplay[screen.displayID] = "wallpaper"

        // 找出「原始桌布」
        let info: OriginalInfo
        if currentIsOurs {
            guard let known = settings.originals[current.lastPathComponent] else { return }
            info = known
        } else {
            info = OriginalInfo(path: current.path, options: ws.desktopImageOptions(for: screen) ?? [:])
        }

        let source = URL(fileURLWithPath: info.path)
        let spec = RenderSpec.make(for: screen, original: info, settings: settings)
        let base = cacheKey(source: source, spec: spec)

        // 已經是最新版本 → 什麼都不用做
        if currentIsOurs && current.deletingPathExtension().lastPathComponent == base { return }

        if let message = failed[base] { lastError = message; return }

        if let existing = existingOutput(base) {
            apply(existing, original: info, to: screen)
            return
        }

        guard !inFlight.contains(base) else { return }
        inFlight.insert(base)

        let outputBase = outputDir.appendingPathComponent(base)
        let displayID = screen.displayID
        let expectedPath = current.standardizedFileURL.path

        renderQueue.async { [weak self] in
            let result = Result { try Renderer.renderFile(source: source, outputBase: outputBase, spec: spec) }
            Task { @MainActor in
                self?.finish(result, base: base, info: info, displayID: displayID, expectedPath: expectedPath)
            }
        }
    }

    private func finish(_ result: Result<URL, Error>, base: String, info: OriginalInfo,
                        displayID: CGDirectDisplayID, expectedPath: String) {
        inFlight.remove(base)
        switch result {
        case .failure(let error):
            let message = error.localizedDescription
            failed[base] = message
            lastError = message
        case .success(let url):
            guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else { return }
            // 合成期間使用者若又換了桌布，就不要覆蓋；下一輪 refresh 會處理新桌布
            guard ws.desktopImageURL(for: screen)?.standardizedFileURL.path == expectedPath else { return }
            apply(url, original: info, to: screen)
        }
    }

    private func apply(_ url: URL, original: OriginalInfo, to screen: NSScreen) {
        var map = settings.originals
        map[url.lastPathComponent] = original
        settings.originals = map

        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSNumber(value: NSImageScaling.scaleAxesIndependently.rawValue),
            .allowClipping: NSNumber(value: true),
            .fillColor: NSColor.black,
        ]
        do {
            try ws.setDesktopImageURL(url, for: screen, options: options)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - 還原

    /// 把目前畫面上（目前的桌面空間）由我們產生的桌布換回原圖
    func restore(screens: [NSScreen]) {
        let map = settings.originals
        for screen in screens {
            guard let current = ws.desktopImageURL(for: screen), isGenerated(current),
                  let info = map[current.lastPathComponent] else { continue }
            let url = URL(fileURLWithPath: info.path)
            guard fm.fileExists(atPath: url.path) else { continue }
            try? ws.setDesktopImageURL(url, for: screen, options: info.options)
        }
    }

    func restoreAll() {
        restore(screens: NSScreen.screens)
        overlay.hideAll()
    }

    /// 量測資料用：每個螢幕的桌布位置與遮蔽方式
    var wallpaperReport: String {
        NSScreen.screens.map { s in
            let path = ws.desktopImageURL(for: s)?.path ?? "?"
            let method: String
            switch methodByDisplay[s.displayID] {
            case "overlay": method = L("浮層（桌布不動）", "Overlay (wallpaper untouched)")
            case "wallpaper": method = L("合成到桌布", "Composited into wallpaper")
            default: method = L("未套用", "Not applied")
            }
            return "\(s.localizedName)\n" + L("桌布：", "Wallpaper: ") + path + "\n" + L("遮蔽方式：", "Method: ") + method
        }.joined(separator: "\n\n") + "\n\n" + L("鎖定畫面瀏海：", "Lock screen notch: ") + lockStatus
    }

    private var lockStatus: String {
        if !SkyLight.shared.available { return L("此版本 macOS 不支援", "not supported on this macOS") }
        if !settings.lockScreen { return L("關閉", "off") }
        return overlay.lockActive ? L("顯示中", "showing") : L("待命（鎖定時出現）", "standby (appears when locked)")
    }

    // MARK: - 狀態

    var statusText: String {
        if !settings.enabled { return L("已暫停", "Paused") }
        if let lastError { return "⚠︎ " + lastError }
        let n = NSScreen.screens.filter { s in
            (ws.desktopImageURL(for: s).map(isGenerated) ?? false) || overlay.activeDisplays.contains(s.displayID)
        }.count
        return n > 0 ? L("已套用到 \(n) 個螢幕", "Active on \(n) display(s)", ja: "\(n)台のディスプレイに適用中")
                     : L("處理中…", "Working…")
    }

    // MARK: - 檔案

    private func cacheKey(source: URL, spec: RenderSpec) -> String {
        let attrs = try? fm.attributesOfItem(atPath: source.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let raw = "\(source.path)|\(mtime)|\(spec.fingerprint)|v1"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return "nb-" + digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private func existingOutput(_ base: String) -> URL? {
        for ext in ["heic", "png"] {
            let url = outputDir.appendingPathComponent(base).appendingPathExtension(ext)
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// 刪除 90 天沒用到、且目前沒有螢幕在用的舊檔
    private func pruneOldFiles() {
        let inUse = Set(NSScreen.screens.compactMap { ws.desktopImageURL(for: $0)?.lastPathComponent })
        guard let files = try? fm.contentsOfDirectory(at: outputDir,
                                                      includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let cutoff = Date().addingTimeInterval(-90 * 86_400)
        var map = settings.originals
        for file in files {
            let name = file.lastPathComponent
            if inUse.contains(name) {
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                continue
            }
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            if date < cutoff || name.hasPrefix(".tmp-") {
                try? fm.removeItem(at: file)
                map[name] = nil
            }
        }
        settings.originals = map
    }
}
