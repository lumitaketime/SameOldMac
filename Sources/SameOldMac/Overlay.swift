import AppKit

/// 影片／空拍類桌布沒辦法改圖，改用「浮層」：一個透明、不能點擊的視窗，
/// 放在桌布正上方、所有 App 視窗與桌面圖示的下方，只在選單列範圍畫黑色瀏海（或半透明選單列、全黑選單列）。
/// 桌布本身完全不動，影片照常播放。
@MainActor
final class OverlayController {
    private var windows: [CGDirectDisplayID: OverlayWindow] = [:]
    /// 最上層的瀏海：蓋過 macOS 選單列的白色漸層、動態島的光暈與它顯示的內容
    private var topWindows: [CGDirectDisplayID: OverlayWindow] = [:]
    /// 鎖定畫面上的瀏海（放在比鎖定畫面還高的空間裡，見 LockScreen.swift）
    private var lockWindows: [CGDirectDisplayID: OverlayWindow] = [:]

    func showTop(on screen: NSScreen, spec: RenderSpec) {
        let id = screen.displayID
        var notchOnly = spec
        notchOnly.mode = .classicNotch          // 只畫瀏海，不畫選單列背景
        let height = spec.notch.height + 2
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - height,
                           width: screen.frame.width, height: height)
        let window = topWindows[id] ?? {
            let w = OverlayWindow(frame: frame, topmost: true)
            topWindows[id] = w
            return w
        }()
        if window.frame != frame { window.setFrame(frame, display: true) }
        window.overlayView.update(spec: notchOnly)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    /// 鎖定畫面也看得到的瀏海：只畫瀏海形狀，不畫選單列背景
    func showLock(on screen: NSScreen, spec: RenderSpec) {
        let id = screen.displayID
        var notchOnly = spec
        notchOnly.mode = .classicNotch
        let height = spec.notch.height + 2
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - height,
                           width: screen.frame.width, height: height)
        let window = lockWindows[id] ?? {
            let w = OverlayWindow(frame: frame, topmost: true)
            w.canBecomeVisibleWithoutLogin = true
            lockWindows[id] = w
            return w
        }()
        if window.frame != frame { window.setFrame(frame, display: true) }
        window.overlayView.update(spec: notchOnly)
        if !window.isVisible { window.orderFrontRegardless() }
        SkyLight.shared.adopt(window)
    }

    func hideLock(_ id: CGDirectDisplayID) {
        lockWindows[id]?.orderOut(nil)
        lockWindows[id] = nil
    }

    var lockActive: Bool { !lockWindows.isEmpty }

    func hideTop(_ id: CGDirectDisplayID) {
        topWindows[id]?.orderOut(nil)
        topWindows[id] = nil
    }

    var activeDisplays: Set<CGDirectDisplayID> { Set(windows.keys) }

    func show(on screen: NSScreen, spec: RenderSpec) {
        let id = screen.displayID
        let height = max(spec.bandHeight, spec.notch.height) + 2
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - height,
                           width: screen.frame.width, height: height)
        let window = windows[id] ?? {
            let w = OverlayWindow(frame: frame)
            windows[id] = w
            return w
        }()
        if window.frame != frame { window.setFrame(frame, display: true) }
        window.overlayView.update(spec: spec)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide(_ id: CGDirectDisplayID) {
        windows[id]?.orderOut(nil)
        windows[id] = nil
    }

    func hideAll() {
        for id in Array(windows.keys) { hide(id) }
        for id in Array(topWindows.keys) { hideTop(id) }
        for id in Array(lockWindows.keys) { hideLock(id) }
    }

    /// 已經拔掉的螢幕
    func prune(keeping ids: Set<CGDirectDisplayID>) {
        for id in Array(windows.keys) where !ids.contains(id) { hide(id) }
        for id in Array(topWindows.keys) where !ids.contains(id) { hideTop(id) }
        for id in Array(lockWindows.keys) where !ids.contains(id) { hideLock(id) }
    }
}

final class OverlayWindow: NSWindow {
    let overlayView: OverlayView

    init(frame: NSRect, topmost: Bool = false) {
        overlayView = OverlayView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        if topmost {
            // 最上層：macOS 允許 App 使用的最高層級（只蓋瀏海那一小塊；滑鼠點擊會穿透）
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        } else {
            // 桌布之上一層：比所有 App 視窗、桌面圖示都低
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        }
        contentView = overlayView
    }

    // 允許視窗放在選單列的位置
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class OverlayView: NSView {
    private let frost = NSVisualEffectView()
    private let shape = ShapeView()
    private var fingerprint = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        frost.material = .menu
        frost.blendingMode = .behindWindow
        frost.state = .active
        frost.isHidden = true
        addSubview(frost)
        shape.frame = bounds
        shape.autoresizingMask = [.width, .height]
        addSubview(shape)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(spec: RenderSpec) {
        frost.isHidden = !spec.mode.frosted
        frost.frame = NSRect(x: 0, y: bounds.height - spec.bandHeight, width: bounds.width, height: spec.bandHeight)
        let fp = spec.fingerprint + "|\(bounds.size)"
        guard fp != fingerprint else { return }
        fingerprint = fp
        shape.spec = spec
        shape.needsDisplay = true
    }
}

final class ShapeView: NSView {
    var spec: RenderSpec?

    override func draw(_ dirtyRect: NSRect) {
        guard let spec, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        if spec.mode.drawsNotch {
            let rect = Renderer.notchRect(spec: spec, canvasWidth: bounds.width, canvasHeight: bounds.height)
            ctx.addPath(Renderer.notchPath(rect: rect, bottomRadius: spec.notch.bottomRadius,
                                           shoulderRadius: spec.notch.shoulderRadius))
            ctx.fillPath()
        } else {
            ctx.fill(CGRect(x: 0, y: bounds.height - spec.bandHeight, width: bounds.width, height: spec.bandHeight + 1))
        }
    }
}

extension WallpaperManager {
    /// 影片／空拍類桌布：macOS 只回報一張靜態縮圖的位置，不能拿來改圖。
    /// 判斷寬鬆一點：誤判的代價只是改用浮層，一樣能遮住動態島。
    nonisolated static func isVideoWallpaper(_ url: URL) -> Bool {
        let p = url.path.lowercased()
        let markers = ["/com.apple.wallpaper/", "/aerials/", "/aerial", "/.wallpapers/", "/thumbnails/",
                       "/thumbnail", ".mov", ".mp4", ".madesktop", "/idleassetsd/", "/customer/"]
        return markers.contains { p.contains($0) }
    }
}
