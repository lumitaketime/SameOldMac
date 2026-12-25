import AppKit
import Metal

/// 仿真翻頁：把書頁拍成圖，交給 CurlOverlayView 畫
extension ReaderView {
    /// 幫一個位置的書頁拍圖。已經拍好或正在拍就不重複。
    @discardableResult
    func captureTextures(_ slot: PageSlot) -> Task<Bool, Never>? {
        guard let renderer = curlOverlay?.renderer, slot.isReady else { return nil }
        if slot.textures.count == slot.pages.count { return nil }
        if let running = slot.textureTask { return running }
        let gen = slot.generation, serial = slot.textureSerial
        let task = Task<Bool, Never> { @MainActor in
            var result: [MTLTexture] = []
            for page in slot.pages {
                guard !Task.isCancelled, let image = await page.snapshot(), gen == slot.generation, serial == slot.textureSerial,
                      let texture = renderer.makeTexture(image) else {
                    if serial == slot.textureSerial { slot.textureTask = nil }
                    return false
                }
                result.append(texture)
            }
            guard !Task.isCancelled, gen == slot.generation, serial == slot.textureSerial else { return false }
            slot.textures = result
            slot.textureTask = nil
            return true
        }
        slot.textureTask = task
        return task
    }

    private func hasTextures(_ slot: PageSlot) -> Bool {
        !slot.pages.isEmpty && slot.textures.count == slot.pages.count
    }

    /// 往 dir 翻要用到的書頁圖都好了嗎
    func curlReady(_ dir: TurnDirection) -> Bool {
        let target = slot(for: dir)
        return curlOverlay != nil && hasTextures(current) && (target.isEmptyEnd || hasTextures(target))
    }

    /// 把目前的狀態整理成一格畫面（docs/page-turn.md 第 5 節「每種情況要畫什麼」的表）
    func makeCurlScene(_ turn: CurlTurn) -> CurlScene? {
        guard let renderer = curlOverlay?.renderer else { return nil }
        func color(_ c: ReaderRGB) -> SIMD4<Float> { SIMD4(Float(c.r), Float(c.g), Float(c.b), 1) }
        let target = slot(for: turnDirection)
        let spread = geometry.pagesPerUnit == 2
        let forward = turnDirection == .next
        // PDF 的紙是掃描出來的顏色，EPUB 是背景主題的顏色
        let lifted = forward || target.isEmptyEnd ? current : target
        let paper = lifted.pages.last { !$0.isBlank }?.pagePaper ?? color(theme.paper)
        let desk = images == nil ? paper : color(theme.desk)
        guard let blank = renderer.solidTexture(paper), let nothing = images == nil ? blank : renderer.solidTexture(desk) else { return nil }
        // 每個位置的圖：lead 是排前面的那頁，trail 是後面那頁。沒有那一頁時，捲起的紙用空白紙，底下看到的是桌面。
        func texture(_ slot: PageSlot, _ i: Int, under: Bool = false) -> MTLTexture {
            !slot.isEmptyEnd && i < slot.textures.count ? slot.textures[i] : (under ? nothing : blank)
        }
        let left = geometry.pageRects[0], right = geometry.pageRects[geometry.pageRects.count - 1]
        // 紙從書脊的外側捲起：書脊在左（或雙頁由左往右）時是右邊那頁
        let forwardRect = spineOnLeft ? right : left
        let front, back, under: MTLTexture
        var underBack: MTLTexture?
        if spread {
            front = forward ? texture(current, 1) : texture(target, 1)
            back = forward ? texture(target, 0) : texture(current, 0)
            under = forward ? texture(target, 1, under: true) : texture(current, 1, under: true)
            underBack = forward ? texture(current, 0, under: true) : texture(target, 0, under: true)
        } else {
            front = forward ? texture(current, 0) : texture(target, 0)
            back = front
            under = forward ? texture(target, 0, under: true) : texture(current, 0, under: true)
        }
        let shape = CurlGeometry.solve(grab: turn.grab, finger: turn.finger, width: turn.width, height: turn.height,
                                       settings: turnSettings)
        // PDF 單頁：紙翻過書脊之後落在桌面上，快翻完時慢慢淡掉
        var fade: Float = 0
        if images != nil, !spread {
            let t = (1 - turn.finger.x / max(turn.width, 1)) / 2, x = min(max((t - 0.6) / 0.37, 0), 1)
            fade = Float(x * x * (3 - 2 * x))
        }
        return CurlScene(
            stage: bounds.size, paper: paper, desk: desk, showsDesk: images != nil, fade: fade, spread: spread,
            spineX: spineOnLeft ? forwardRect.minX : forwardRect.maxX, dir: spineOnLeft ? 1 : -1,
            pageSize: geometry.pageSize, forwardRect: forwardRect,
            backRect: spread ? (spineOnLeft ? left : right) : nil,
            sheetFront: front, sheetBack: back, underForward: under, underBack: underBack,
            shape: shape, settings: turnSettings)
    }

    /// 書的開頭或結尾：要掀起的那一面有沒有紙（PDF 的封面自己一頁時，另一邊是桌面，沒有東西可以掀）
    func canLiftBoundary(_ dir: TurnDirection) -> Bool {
        guard images != nil else { return true }
        guard geometry.pagesPerUnit == 2 else { return dir == .next }
        let side = dir == .next ? 1 : 0
        return side < current.pages.count && !current.pages[side].isBlank
    }

    func renderCurl() {
        guard let turn = curl, let scene = makeCurlScene(turn) else { return }
        curlOverlay?.show(scene)
    }

    /// 這台電腦能不能用仿真翻頁
    public var supportsCurl: Bool { curlOverlay != nil }

    /// 畫出翻到一半的樣子（自動測試檢查捲頁畫面用）。forward 往下一頁，progress 0～1。
    public func curlPreview(forward: Bool, progress p: Double, cornerDrag: Bool) async -> CGImage? {
        let dir: TurnDirection = forward ? .next : .previous
        guard phase == .idle, let renderer = curlOverlay?.renderer else { return nil }
        _ = await current.task?.value
        _ = await slot(for: dir).task?.value
        _ = await captureTextures(current)?.value
        _ = await captureTextures(slot(for: dir))?.value
        guard phase == .idle, curlReady(dir) else { return nil }
        turnDirection = dir
        var turn = CurlTurn(width: Double(geometry.pageSize.width), height: Double(geometry.pageSize.height),
                            grabY: Double(geometry.pageSize.height) * (cornerDrag ? 1 : 0.5), forward: forward)
        turn.autoStep(p, lift: cornerDrag ? 0.25 : 0)
        guard let scene = makeCurlScene(turn) else { return nil }
        return renderer.image(scene, scale: window?.backingScaleFactor ?? 2)
    }
}
