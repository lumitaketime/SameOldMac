import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var isBuiltIn: Bool { CGDisplayIsBuiltin(displayID) != 0 }

    /// 動態島／瀏海在選單列上保留的水平範圍（pt，從這個螢幕左緣算起）
    var cameraGap: ClosedRange<CGFloat>? {
        guard let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        // 這兩個矩形可能是「全域座標」或「螢幕自身座標」，兩種都處理
        let originX = abs(left.minX - frame.minX) < 1 ? frame.minX : 0
        let lo = left.maxX - originX
        let hi = right.minX - originX
        guard hi > lo, hi - lo < frame.width / 2 else { return nil }
        return lo...hi
    }

    /// 選單列高度（pt）；選單列設成自動隱藏時是 0
    var menuBarHeight: CGFloat { frame.maxY - visibleFrame.maxY }

    /// 黑色區域要多高（pt）
    /// 新款 PROLED 的鏡頭開孔比舊瀏海低，選單列也跟著變深，所以「不寫死數字」，
    /// 直接取系統回報的安全區上緣（鏡頭底部）與選單列高度的較大值。
    var topBandHeight: CGFloat {
        var h = max(safeAreaInsets.top, menuBarHeight)
        if let l = auxiliaryTopLeftArea { h = max(h, l.height) }
        if h <= 0 { h = 24 }   // 外接螢幕＋自動隱藏選單列時的保底值
        return h
    }

    /// 實體尺寸（mm）
    var physicalSizeMM: CGSize { CGDisplayScreenSize(displayID) }

    /// 原生面板解析度（像素），例如 14 吋 PROLED 是 3024×1986
    var nativePixelSize: CGSize? {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else { return nil }
        let best = modes.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        return best.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
    }

    /// 是否為 PROLED MacBook Pro（以已知的面板解析度判斷）
    var looksLikePROLED: Bool {
        guard isBuiltIn, let n = nativePixelSize else { return false }
        let known: [(Int, Int)] = [(3024, 1986), (3472, 2266)]   // 14 吋、16 吋
        return known.contains { abs(Int(n.width) - $0.0) <= 4 && abs(Int(n.height) - $0.1) <= 4 }
    }

    /// 給使用者核對用的量測資料
    @MainActor
    var diagnostics: String {
        let mm = physicalSizeMM
        let native = nativePixelSize.map { "\(Int($0.width))×\(Int($0.height))" } ?? "?"
        let gap = cameraGap.map {
            String(format: L("%.1f – %.1f（寬 %.1f pt）", "%.1f – %.1f (width %.1f pt)"),
                   $0.lowerBound, $0.upperBound, $0.upperBound - $0.lowerBound)
        } ?? L("無", "none")
        let shape = RenderSpec.resolvedNotch(screen: self, widthSetting: Settings.shared.notchWidth, extraHeight: 0)
        let notchSize = String(format: "%.1f × %.1f pt", shape.width, shape.height)
        return [
            "\(localizedName)\(isBuiltIn ? L("（內建）", " (built-in)") : "")",
            L("面板原生解析度：", "Native panel: ") + native + (looksLikePROLED ? "  → PROLED" : ""),
            L("目前畫面：", "Current mode: ") + String(format: "%.0f×%.0f pt @%.0fx", frame.width, frame.height, backingScaleFactor),
            L("實體尺寸：", "Physical size: ") + String(format: "%.0f×%.0f mm", mm.width, mm.height),
            L("選單列高度：", "Menu bar height: ") + String(format: "%.1f pt", menuBarHeight),
            L("安全區上緣（鏡頭底部）：", "Safe-area top (camera bottom): ") + String(format: "%.1f pt", safeAreaInsets.top),
            L("動態島保留區：", "Camera area: ") + gap,
            L("→ 黑色區域高度：", "→ Black band height: ") + String(format: "%.1f pt", topBandHeight),
            L("→ 仿瀏海大小：", "→ Classic notch: ") + notchSize,
        ].joined(separator: "\n")
    }
}

extension OriginalInfo {
    init(path: String, options: [NSWorkspace.DesktopImageOptionKey: Any]) {
        self.path = path
        self.scaling = (options[.imageScaling] as? NSNumber)?.uintValue
            ?? NSImageScaling.scaleProportionallyUpOrDown.rawValue
        self.clip = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        if let c = (options[.fillColor] as? NSColor)?.usingColorSpace(.sRGB) {
            self.fill = [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
        } else {
            self.fill = nil
        }
    }

    /// 還原時要用的 NSWorkspace 選項
    var options: [NSWorkspace.DesktopImageOptionKey: Any] {
        var o: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSNumber(value: scaling),
            .allowClipping: NSNumber(value: clip),
        ]
        if let f = fill, f.count == 3 {
            o[.fillColor] = NSColor(srgbRed: f[0], green: f[1], blue: f[2], alpha: 1)
        }
        return o
    }

    var wallpaperScaling: WallpaperScaling {
        switch NSImageScaling(rawValue: scaling) {
        case .scaleAxesIndependently: return .stretch
        case .scaleNone: return .center
        case .scaleProportionallyDown: return .fitDown
        default: return clip ? .fill : .fit
        }
    }
}

extension RenderSpec {
    /// 仿瀏海外形：依螢幕實體尺寸換算成舊款瀏海的大小，再確保蓋得住新款比較低的鏡頭
    @MainActor
    static func resolvedNotch(screen: NSScreen, widthSetting: Double, extraHeight: CGFloat) -> NotchShape {
        let scale = screen.backingScaleFactor
        let mm = screen.physicalSizeMM
        var shape: NotchShape = mm.width > 50 ? .classic(pointsPerMM: screen.frame.width / mm.width) : .fallback
        if widthSetting > 0 { shape.width = CGFloat(widthSetting) }
        if let gap = screen.cameraGap { shape.width = max(shape.width, gap.upperBound - gap.lowerBound + 8) }
        // 高度：至少到鏡頭下緣再多 1 pt（safeAreaInsets.top = 鏡頭／瀏海底部）
        let cameraBottom = screen.safeAreaInsets.top
        if cameraBottom > 0 { shape.height = max(shape.height, cameraBottom + 1) }
        shape.height = max(4, shape.height + extraHeight)
        shape.height = (shape.height * scale).rounded(.up) / scale
        return shape
    }

    @MainActor
    static func make(for screen: NSScreen, original: OriginalInfo, settings: Settings) -> RenderSpec {
        let scale = screen.backingScaleFactor
        let frame = screen.frame
        let extra = CGFloat(settings.extraHeight)
        var band = screen.topBandHeight + extra
        band = max(4, (band * scale).rounded(.up) / scale)   // 對齊實體像素，避免邊緣出現灰線
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return RenderSpec(
            pixelWidth: Int((frame.width * scale).rounded()),
            pixelHeight: Int((frame.height * scale).rounded()),
            scale: scale,
            bandHeight: band,
            gap: screen.cameraGap,
            mode: settings.mode,
            notch: resolvedNotch(screen: screen, widthSetting: settings.notchWidth, extraHeight: extra),
            scaling: original.wallpaperScaling,
            fill: original.fill ?? [0, 0, 0],
            darkMenuBar: dark
        )
    }
}
