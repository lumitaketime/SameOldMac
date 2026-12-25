import AppKit

/// 放大 PDF 的書頁：雙指張開、⌘＋／⌘－、在書頁中間點兩下。放大時捲動或拖曳是移動書頁，翻頁就恢復原來大小。
extension ReaderView {
    public var canZoom: Bool { images != nil && zoomEnabled }
    public var isZoomed: Bool { zoomView != nil }
    static let maxZoom: CGFloat = 5

    /// 放大到幾倍；around 是畫面上不動的那一點
    public func zoom(to scale: CGFloat, around p: CGPoint? = nil) {
        guard canZoom, current.isReady else { return }
        if scale <= 1.02 { endZoom(); return }
        let view: PageZoomView
        if let zoomView {
            view = zoomView
        } else {
            guard phase == .idle || isPosing else { return }
            endPose()
            view = PageZoomView(reader: self)
            zoomView = view
            addSubview(view)
            delegate?.readerView(self, didZoom: true)
        }
        view.zoom(to: min(scale, Self.maxZoom), around: p ?? CGPoint(x: bounds.midX, y: bounds.midY))
    }

    public func zoom(by k: CGFloat) { zoom(to: (zoomView?.scale ?? 1) * k) }

    public func endZoom() {
        guard let zoomView else { return }
        zoomView.removeFromSuperview()
        self.zoomView = nil
        delegate?.readerView(self, didZoom: false)
    }

    /// 觸控板雙指張開／捏合
    func pinched(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let now = zoomView?.scale ?? 1
        // 捏合時先縮到剛好一頁，手指放開才收起來
        let wanted = max(now * (1 + event.magnification), 1.021)
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            if now < 1.08 { endZoom() }
        } else if zoomView != nil || event.magnification > 0 {
            zoom(to: wanted, around: p)
        }
    }

    /// 觸控板兩指點兩下
    func doubleTapped(_ event: NSEvent) {
        if isZoomed { endZoom() } else { zoom(to: 2, around: convert(event.locationInWindow, from: nil)) }
    }
}

/// 放大後的書頁：蓋在原來的畫面上
@MainActor
final class PageZoomView: NSView {
    private weak var reader: ReaderView?
    private(set) var scale: CGFloat = 1
    /// 原來畫面的 (0, 0) 現在在哪裡
    private var origin: CGPoint = .zero
    private var panes: [(view: NSView, rect: CGRect, page: Int, side: Int)] = []
    private let content: CGRect
    private var sharpenTask: Task<Void, Never>?
    private var lastDrag: CGPoint = .zero

    init(reader: ReaderView) {
        self.reader = reader
        content = reader.geometry.pageRects.reduce(reader.geometry.pageRects[0]) { $0.union($1) }
        super.init(frame: reader.bounds)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = reader.stageColor.cgColor
        for (i, page) in reader.current.pages.enumerated() where !page.isBlank {
            guard let image = page.pageImage, let info = page.info else { continue }
            let v = NSView(frame: page.frame)
            v.wantsLayer = true
            v.layer?.contentsGravity = .resize
            v.layer?.contents = image
            addSubview(v)
            panes.append((v, page.frame, info.offset, i))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func zoom(to s: CGFloat, around p: CGPoint) {
        let k = s / scale
        origin = CGPoint(x: p.x - (p.x - origin.x) * k, y: p.y - (p.y - origin.y) * k)
        scale = s
        place()
    }

    func pan(dx: CGFloat, dy: CGFloat) {
        origin.x += dx
        origin.y += dy
        place()
    }

    /// 書頁比畫面大時不能移出邊緣，比畫面小時放在中間
    private func place() {
        func clamp(_ o: CGFloat, _ low: CGFloat, _ size: CGFloat, _ room: CGFloat) -> CGFloat {
            let gap: CGFloat = 12, long = size * scale
            if long + gap * 2 <= room { return (room - long) / 2 - low * scale }
            return min(max(o, room - gap - (low + size) * scale), gap - low * scale)
        }
        origin.x = clamp(origin.x, content.minX, content.width, bounds.width)
        origin.y = clamp(origin.y, content.minY, content.height, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for pane in panes {
            pane.view.frame = CGRect(x: origin.x + pane.rect.minX * scale, y: origin.y + pane.rect.minY * scale,
                                     width: pane.rect.width * scale, height: pane.rect.height * scale)
        }
        CATransaction.commit()
        sharpen()
    }

    /// 停下來之後，照放大後的大小重畫一次，字才清楚
    private func sharpen() {
        sharpenTask?.cancel()
        let s = scale
        sharpenTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self, !Task.isCancelled, let reader = self.reader, self.sharpened != s else { return }
            for pane in self.panes {
                let full = pane.rect.width * s * (self.window?.backingScaleFactor ?? 2)
                let w = min(full, 5000, 5000 * pane.rect.width / max(pane.rect.height, 1)), h = w * pane.rect.height / pane.rect.width
                let image = await reader.zoomedImage(page: pane.page, width: Int(w), height: Int(h), side: pane.side)
                guard !Task.isCancelled, let image else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                pane.view.layer?.contents = image
                CATransaction.commit()
            }
            self.sharpened = s
        }
    }
    private var sharpened: CGFloat = 1

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { reader?.endZoom(); return }
        lastDrag = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pan(dx: p.x - lastDrag.x, dy: p.y - lastDrag.y)
        lastDrag = p
    }
}
