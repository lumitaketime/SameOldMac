import AppKit
import WebKit

/// 頁面要捲到哪裡
public enum PageTarget: Equatable, Sendable {
    case page(Int)
    case last
    case offset(Int)
    case fraction(Double)
    case fragment(String)

    var jsValue: [String: Any] {
        switch self {
        case .page(let p): return ["type": "page", "value": p]
        case .last: return ["type": "last"]
        case .offset(let o): return ["type": "offset", "value": o]
        case .fraction(let f): return ["type": "fraction", "value": f]
        case .fragment(let id): return ["type": "fragment", "value": id]
        }
    }
}

/// 分頁程式回報的狀態
public struct PageInfo: Decodable, Equatable, Sendable {
    public let count: Int
    public let page: Int
    public let vertical: Bool
    public let axis: String
    /// 這一頁第一個字是全章第幾個字
    public let offset: Int
    /// 下一頁第一個字是全章第幾個字
    public let end: Int
    public let totalChars: Int
    /// Inkback 做的書：這一頁開頭的段落在原書第幾頁
    public let source: Int?

    init(count: Int, page: Int, offset: Int, end: Int, source: Int?) {
        (self.count, self.page, self.offset, self.end, self.source) = (count, page, offset, end, source)
        (vertical, axis, totalChars) = (false, "x", count)
    }
}

/// 書頁上的一段標記：螢光筆，或搜尋跳過去的字（id 是空的）
struct PageMark: Equatable, Sendable {
    var id: String
    var start: Int
    var end: Int
    /// ReaderCSS 裡 ::highlight() 的名字
    var name: String

    var jsValue: [String: Any] { ["id": id, "start": start, "end": end, "name": name] }
}

/// 網頁回報的選取（或點到的螢光筆）；rect 是書頁文字區的座標
struct PageSelection {
    var start: Int
    var end: Int
    var text: String
    var markID: String?
    var sourcePage: Int?
    var rect: CGRect

    init?(_ body: [String: Any]) {
        guard let start = body["start"] as? Int, let end = body["end"] as? Int, start < end,
              let x = body["x"] as? Double, let y = body["y"] as? Double,
              let w = body["w"] as? Double, let h = body["h"] as? Double else { return nil }
        self.start = start
        self.end = end
        text = body["text"] as? String ?? ""
        markID = (body["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        sourcePage = (body["page"] as? String).flatMap(Int.init)
        rect = CGRect(x: x, y: y, width: w, height: h)
    }
}

@MainActor
protocol BookPageViewDelegate: AnyObject {
    func pageView(_ view: BookPageView, didTapAt point: CGPoint)
    func pageView(_ view: BookPageView, didActivateLink url: URL)
    func pageViewContentProcessDidTerminate(_ view: BookPageView)
}

/// 書頁用的 WKWebView：不自己捲動，右鍵選單拿掉網頁專用的項目
final class PageWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        // 不讓書頁自己捲動；翻頁由 ReaderView 處理
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let unwanted: Set<String> = [
            "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
            "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
            "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
            "WKMenuItemIdentifierOpenFrameInNewWindow", "WKMenuItemIdentifierInspectElement",
            "WKMenuItemIdentifierOpenMediaInNewWindow", "WKMenuItemIdentifierDownloadMedia",
        ]
        for item in menu.items where unwanted.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
        // 開頭或結尾多出來的分隔線
        while let first = menu.items.first, first.isSeparatorItem { menu.removeItem(first) }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        super.willOpenMenu(menu, with: event)
    }
}

/// 一頁。EPUB：紙色底，中間是排好版的 WKWebView（四周的留白就是邊界）；PDF：畫好的書頁圖填滿整頁。
@MainActor
final class BookPageView: NSView, WKNavigationDelegate {
    /// 用到才建立：PDF 的書頁不需要網頁
    private(set) lazy var webView: PageWebView = makeWebView()
    private var hasWebView = false
    private let configuration: WKWebViewConfiguration
    /// PDF 的書頁圖
    private(set) var pageImage: CGImage?
    /// 這一頁紙的顏色（翻過去時單頁模式的背面）
    private(set) var pagePaper: SIMD4<Float>?
    private var imageLayer: CALayer?
    weak var delegate: BookPageViewDelegate?

    private(set) var chapterURL: URL?
    private(set) var spine: Int?
    private(set) var info: PageInfo?
    private(set) var isBlank = false

    private let world: WKContentWorld
    private var navigationWaiter: CheckedContinuation<Bool, Never>?
    private var loadToken = 0
    private var currentNavigation: WKNavigation?
    private var appliedCSS: String?
    private var appliedSize: CGSize = .zero
    /// 畫著第幾版的標記；-1 是還沒畫
    private(set) var marksRevision = -1
    /// 這台 Mac 的 WebKit 能不能畫螢光筆（自動測試用）
    private(set) var marksWork = true
    private let ribbonView = RibbonView()

    /// 右上角的書籤緞帶
    var hasRibbon: Bool {
        get { !ribbonView.isHidden }
        set { ribbonView.isHidden = !newValue }
    }

    var textRect: CGRect = .zero {
        didSet { if textRect != oldValue { needsLayout = true } }
    }

    var paperColor: NSColor = .white {
        didSet {
            layer?.backgroundColor = paperColor.cgColor
            if hasWebView { webView.underPageBackgroundColor = paperColor }
        }
    }

    init(configuration: WKWebViewConfiguration, world: WKContentWorld) {
        self.configuration = configuration
        self.world = world
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = paperColor.cgColor
        ribbonView.isHidden = true
        addSubview(ribbonView)
    }

    private func makeWebView() -> PageWebView {
        let v = PageWebView(frame: textRect.integral, configuration: configuration)
        v.navigationDelegate = self
        v.allowsBackForwardNavigationGestures = false
        v.allowsMagnification = false
        v.allowsLinkPreview = false
        v.underPageBackgroundColor = paperColor
        v.alphaValue = 0
        v.isHidden = isBlank
        // 緞帶要在最上面
        addSubview(v, positioned: .below, relativeTo: ribbonView)
        hasWebView = true
        return v
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        if hasWebView { webView.frame = textRect.integral }
        if let imageLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.frame = bounds
            CATransaction.commit()
        }
        ribbonView.frame = RibbonView.frame(in: bounds)
    }

    func setBlank(_ blank: Bool) {
        isBlank = blank
        if hasWebView { webView.isHidden = blank }
        if blank, pageImage != nil { setImage(nil) }
    }

    // MARK: - PDF 的書頁

    /// 準備顯示一張書頁圖；exists 是 false：這一邊沒有紙，只看得到桌面
    func prepareImage(exists: Bool, info: PageInfo) {
        isBlank = !exists
        spine = 0
        self.info = info
        if !exists { setImage(nil) }
    }

    func setImage(_ image: CGImage?) {
        pageImage = image
        pagePaper = image.flatMap(PagePainter.paperColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if imageLayer == nil, image != nil {
            let l = CALayer()
            l.contentsGravity = .resize
            l.zPosition = -1
            layer?.insertSublayer(l, at: 0)
            l.frame = bounds
            imageLayer = l
        }
        imageLayer?.contents = image
        CATransaction.commit()
    }

    private var showsImages: Bool { !hasWebView }

    /// 載入一章；已經載入同一章就直接回傳
    func load(spine: Int, url: URL, readAccess: URL) async -> Bool {
        if chapterURL == url, info != nil, !isBlank { return true }
        loadToken += 1
        let token = loadToken
        navigationWaiter?.resume(returning: false)
        navigationWaiter = nil
        chapterURL = url
        self.spine = spine
        info = nil
        appliedCSS = nil
        marksRevision = -1
        webView.alphaValue = 0
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            navigationWaiter = c
            currentNavigation = webView.loadFileURL(url, allowingReadAccessTo: readAccess)
        }
        return ok && token == loadToken
    }

    /// 套用樣式並分頁，再捲到 target。樣式與大小都沒變時只捲動。
    func apply(css: String, target: PageTarget) async -> PageInfo? {
        layoutSubtreeIfNeeded()
        let size = webView.frame.size
        let token = loadToken
        if appliedCSS == css, appliedSize == size, info != nil {
            return await go(target)
        }
        let body = """
        if (document.fonts && document.fonts.ready) { await document.fonts.ready; }
        if (!window.inkback) { return null; }
        return window.inkback.apply(css, target);
        """
        guard let s = await call(body, ["css": css, "target": target.jsValue]), let i = decode(s) else { return nil }
        // 等的時候已經換載別章：這是舊章的結果，不能記成新章已經排好
        guard token == loadToken else { return nil }
        appliedCSS = css
        appliedSize = size
        info = i
        webView.alphaValue = 1
        return i
    }

    func go(_ target: PageTarget) async -> PageInfo? {
        let token = loadToken
        guard let s = await call("return window.inkback ? window.inkback.go(target) : null;", ["target": target.jsValue]),
              let i = decode(s), token == loadToken else { return nil }
        info = i
        return i
    }

    /// 有沒有套用閱讀器的樣式並分頁（自動測試用）
    func isStyled() async -> Bool {
        if showsImages { return pageImage != nil }
        return await call("return (window.inkback && window.inkback.styled()) ? '1' : null;") != nil
    }

    /// 樣式或大小變了，下一次 apply 一定重新分頁
    func invalidateLayout() {
        appliedCSS = nil
    }

    /// 換上這一章的標記；已經是這一版就不動
    func setMarks(_ marks: [PageMark], revision: Int) async {
        guard hasWebView, info != nil, marksRevision != revision else { return }
        let token = loadToken
        let done = await call("return window.inkback ? window.inkback.setMarks(list) : null;", ["list": marks.map(\.jsValue)])
        guard token == loadToken else { return }
        marksRevision = max(marksRevision, revision)
        marksWork = done == "1"
    }

    /// 自動測試用：選取一段文字，和用滑鼠選的一樣
    func select(_ start: Int, _ end: Int) async -> String? {
        await call("return window.inkback ? window.inkback.select(start, end) : null;", ["start": start, "end": end])
    }

    /// 自動測試用：一段文字在這個 view 裡的外框；不在這一頁回傳 nil
    func box(_ start: Int, _ end: Int) async -> CGRect? {
        guard let s = await call("return window.inkback ? window.inkback.box(start, end) : null;", ["start": start, "end": end]),
              let b = try? JSONDecoder().decode([String: Double].self, from: Data(s.utf8)),
              let x = b["x"], let y = b["y"], let w = b["w"], let h = b["h"] else { return nil }
        return CGRect(x: webView.frame.minX + x, y: webView.frame.minY + y, width: w, height: h)
    }

    func clearSelection() async {
        guard hasWebView else { return }
        _ = await call("return window.inkback ? window.inkback.clearSelection() : null;")
    }

    /// 等畫面真的畫好（兩個 animation frame）
    func waitForPaint() async {
        guard hasWebView else { return }
        _ = await call("await Promise.race([new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))), new Promise(r => setTimeout(r, 400))]); return '{}';")
    }

    /// 這一頁的圖（紙色底＋排好的字），實際像素大小
    func snapshot() async -> CGImage? {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        if showsImages, !hasRibbon, let pageImage { return pageImage }
        var webImage: CGImage?
        if hasWebView, !isBlank, info != nil {
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = true
            let image: NSImage? = await withCheckedContinuation { (c: CheckedContinuation<NSImage?, Never>) in
                webView.takeSnapshot(with: config) { image, _ in c.resume(returning: image) }
            }
            webImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(paperColor.usingColorSpace(.sRGB)?.cgColor ?? paperColor.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        if let img = webImage {
            let r = webView.frame
            // CGContext 的原點在左下；這個 view 是上下翻轉的
            ctx.draw(img, in: CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height))
        }
        if let pageImage { ctx.draw(pageImage, in: CGRect(origin: .zero, size: size)) }
        if hasRibbon {
            let r = ribbonView.frame
            ctx.translateBy(x: r.minX, y: size.height - r.minY)
            ctx.scaleBy(x: 1, y: -1)
            RibbonView.draw(in: ctx, size: r.size)
        }
        return ctx.makeImage()
    }

    // MARK: - JavaScript

    private func call(_ body: String, _ args: [String: Any] = [:]) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            webView.callAsyncJavaScript(body, arguments: args, in: nil, in: world) { result in
                switch result {
                case .success(let v):
                    c.resume(returning: v as? String)
                case .failure(let e):
                    NSLog("Inkback：分頁程式錯誤 %@", String(describing: e))
                    c.resume(returning: nil)
                }
            }
        }
    }

    private func decode(_ s: String) -> PageInfo? {
        try? JSONDecoder().decode(PageInfo.self, from: Data(s.utf8))
    }

    // MARK: - WKNavigationDelegate

    private func finishNavigation(_ ok: Bool) {
        navigationWaiter?.resume(returning: ok)
        navigationWaiter = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === currentNavigation else { return }
        finishNavigation(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // 換了別章而被取消的舊載入，不算這次失敗
        guard navigation === currentNavigation else { return }
        NSLog("Inkback：載入失敗 %@", String(describing: error))
        finishNavigation(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // 換了別章而被取消的舊載入，不算這次失敗
        guard navigation === currentNavigation else { return }
        NSLog("Inkback：載入失敗 %@", String(describing: error))
        finishNavigation(false)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            delegate?.pageView(self, didActivateLink: url)
            return .cancel
        }
        return .allow
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        info = nil
        chapterURL = nil
        appliedCSS = nil
        marksRevision = -1
        finishNavigation(false)
        delegate?.pageViewContentProcessDidTerminate(self)
    }

    /// 分頁程式回報的點擊（網頁座標，原點在書頁文字區左上）
    func handleTap(x: Double, y: Double) {
        let p = CGPoint(x: webView.frame.minX + x, y: webView.frame.minY + y)
        delegate?.pageView(self, didTapAt: p)
    }
}

/// 書籤緞帶：從書頁上緣垂下來的紅色緞帶
@MainActor
final class RibbonView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 靠右上角；工具列的按鈕會讓出這個位置
    static func frame(in page: CGRect) -> CGRect { CGRect(x: page.maxX - 38, y: 0, width: 18, height: 40) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.draw(in: ctx, size: bounds.size)
    }

    /// 原點在左上、y 往下
    static func draw(in ctx: CGContext, size: CGSize) {
        ctx.setFillColor(CGColor(srgbRed: 0.83, green: 0.2, blue: 0.18, alpha: 1))
        ctx.move(to: CGPoint(x: 0, y: 0))
        ctx.addLine(to: CGPoint(x: size.width, y: 0))
        ctx.addLine(to: CGPoint(x: size.width, y: size.height))
        ctx.addLine(to: CGPoint(x: size.width / 2, y: size.height - size.width * 0.42))
        ctx.addLine(to: CGPoint(x: 0, y: size.height))
        ctx.closePath()
        ctx.fillPath()
    }
}
