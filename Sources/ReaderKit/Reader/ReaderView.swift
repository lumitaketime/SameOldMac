import AppKit
import WebKit
import InkbackCore

public enum TurnDirection: Sendable {
    case next, previous
}

/// 目前顯示的頁面狀態，給介面顯示頁碼與存位置
public struct ReaderPageState: Equatable, Sendable {
    public var spine: Int
    /// 章內第幾頁（從 0 開始；雙頁模式是左右兩頁中排前面的那頁）
    public var pageInChapter: Int
    public var pagesInChapter: Int
    /// 這個畫面有幾頁（雙頁模式在章末可能只有 1 頁）
    public var pagesShown: Int
    /// 這個畫面之後的第一個字，是全章第幾個字
    public var endOffset: Int
    /// Inkback 做的書：這個畫面開頭的段落在原書第幾頁
    public var sourcePage: Int?
    /// 全書第幾頁（從 1 開始）；還在算頁數時是 nil
    public var globalPage: Int?
    public var totalPages: Int?
    public var position: BookPosition
    public var isAtStart: Bool
    public var isAtEnd: Bool

    /// 這個畫面的文字是全章第幾個字到第幾個字；只有圖的頁也至少算一個字
    public var offsets: Range<Int> { position.offset ..< max(endOffset, position.offset + 1) }
    public func shows(spine s: Int, offset: Int) -> Bool { s == spine && offsets.contains(offset) }
}

/// 使用者選取的文字，或點到的螢光筆
public struct ReaderSelection: Equatable, Sendable, Identifiable {
    public var spine: Int
    public var start: Int
    public var end: Int
    public var text: String
    /// 點到的是哪一段螢光筆；nil 是新選取的文字
    public var markID: String?
    /// Inkback 做的書：這一段在原書第幾頁開始
    public var sourcePage: Int?
    /// 在 ReaderView 裡的位置，選單從這裡彈出來
    public var rect: CGRect

    public var id: String { "\(spine)-\(start)-\(end)-\(markID ?? "")" }

    public init(spine: Int, start: Int, end: Int, text: String, markID: String?, sourcePage: Int?, rect: CGRect) {
        (self.spine, self.start, self.end, self.text) = (spine, start, end, text)
        (self.markID, self.sourcePage, self.rect) = (markID, sourcePage, rect)
    }
}

@MainActor
public protocol ReaderViewDelegate: AnyObject {
    func readerView(_ view: ReaderView, didShow state: ReaderPageState)
    func readerViewDidTapCenter(_ view: ReaderView)
    func readerView(_ view: ReaderView, pointerMovedTo location: CGPoint)
    func readerView(_ view: ReaderView, didFail message: String)
    /// ⌘＋／⌘－：delta 是 +1 或 -1
    func readerView(_ view: ReaderView, changeFontSizeBy delta: Int)
    /// PDF 放大了，或恢復原來大小
    func readerView(_ view: ReaderView, didZoom zoomed: Bool)
    /// 選取了文字，或點了螢光筆
    func readerView(_ view: ReaderView, didSelect selection: ReaderSelection)
}

@MainActor
final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: ReaderView?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.handleScriptMessage(message)
    }
}

/// 閱讀視窗的書頁區：三個位置（目前、下一個、上一個）輪流使用，翻頁時把下一個換到前面。
@MainActor
public final class ReaderView: NSView {
    /// 自動測試用：測試機開了「減少動態效果」，仍要拍仿真翻頁
    public static var ignoresReduceMotion = false

    public weak var delegate: ReaderViewDelegate?
    public private(set) var book: EPUBBook?
    public private(set) var readerAppearance = ReaderAppearance()
    public private(set) var theme: ReaderTheme = .white
    public var turnSettings = PageTurnSettings() {
        didSet { if turnSettings != oldValue { refreshPose() } }
    }
    /// 鍵盤翻頁（目錄打開時關掉，讓方向鍵給目錄用）
    public var keyboardEnabled = true

    private var root: URL?
    /// PDF 這種一頁一張圖的書；EPUB 是 nil
    private(set) var images: PageImageSource?
    private var imageCache: PageImageCache?
    /// 雙頁時第一頁（封面）自己一頁
    private(set) var firstPageAlone = true
    private(set) var css = ""
    private(set) var geometry = ReaderGeometry.zero
    private(set) var isVertical = false

    private let world = WKContentWorld.world(name: "Inkback")
    private let messageProxy = ScriptMessageProxy()
    private let configuration: WKWebViewConfiguration

    let pagesContainer = SlotContainerView()
    private let counterHolder = PassThroughView()
    let edgeOverlay = EdgeOverlayView()
    /// 仿真翻頁的畫布；這台電腦沒有可用的 Metal 時是 nil，改用滑動
    let curlOverlay = CurlOverlayView(renderer: CurlRenderer.shared)
    private(set) var current: PageSlot
    private(set) var next: PageSlot
    private(set) var previous: PageSlot
    private var counterPage: BookPageView!

    private var counts: [Int: Int] = [:]
    private var layoutKey = 0

    // 螢光筆、搜尋標示、書籤
    private var marks: [Int: [PageMark]] = [:]
    private var marksRevision = 0
    private var bookmarks: [Int: [Int]] = [:]
    /// 翻頁途中標記變了：翻完再重拍書頁圖
    var needsRecapture = false
    private(set) var ignoreTapsUntil: CFTimeInterval = 0
    private var countingTask: Task<Void, Never>?
    private var relayoutTask: Task<Void, Never>?
    private var pendingPosition: BookPosition?
    private(set) var lastState: ReaderPageState?
    /// 每顯示一次新的頁面就加一（自動測試用來等畫面換好）
    public private(set) var stateSerial = 0

    // 翻頁狀態（ReaderView+Turn.swift）
    var phase: TurnPhase = .idle
    var turnDirection: TurnDirection = .next
    var progress: Double = 0
    var velocity: Double = 0
    var settleTarget: Double = 0
    var autoStart: CFTimeInterval = 0
    var autoDuration: Double = 0.5
    var queuedTurns: [TurnDirection] = []
    var waitingForSlot = false
    var boundaryTurn = false
    var turnLink: CADisplayLink?
    var lastFrameTime: CFTimeInterval = 0
    var samples: [(t: CFTimeInterval, p: Double)] = []
    /// 這一次翻頁實際用的方式（書頁圖還沒拍好時，仿真會暫時改成滑動）
    var activeStyle: PageTurnStyle = .slide
    var curl: CurlTurn?
    var fingerSamples: [(t: CFTimeInterval, f: SIMD2<Double>)] = []

    // 輸入（ReaderView+Input.swift）
    var monitors: [Any] = []
    /// 鍵盤翻頁要不要攔（設定裡的試翻不攔）
    public var capturesKeys = true
    /// 可不可以放大（設定裡的試翻不行）
    public var zoomEnabled = true
    var gesture = TrackpadGesture()
    var drag = EdgeDrag()
    var lastWheelTurn: CFTimeInterval = 0
    var wheelAccumulator: CGFloat = 0

    // 放大 PDF（ReaderView+Zoom.swift）
    var zoomView: PageZoomView?
    /// 設定裡的試翻：停在翻到一半的樣子（ReaderView+Pose.swift）
    var isPosing = false
    var wantedPose: Double?

    public override init(frame frameRect: NSRect) {
        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        config.userContentController = ucc
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.suppressesIncrementalRendering = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        configuration = config
        current = PageSlot(name: "current")
        next = PageSlot(name: "next")
        previous = PageSlot(name: "previous")
        super.init(frame: frameRect)

        if let url = Bundle(for: ReaderView.self).url(forResource: "paginator", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            ucc.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        } else {
            NSLog("Inkback：找不到 paginator.js")
        }
        messageProxy.owner = self
        ucc.add(messageProxy, contentWorld: world, name: "inkback")

        wantsLayer = true
        counterHolder.wantsLayer = true
        addSubview(counterHolder)
        pagesContainer.wantsLayer = true
        pagesContainer.layer?.masksToBounds = true
        pagesContainer.reader = self
        addSubview(pagesContainer)
        for slot in [previous, next, current] { pagesContainer.addSubview(slot) }
        orderSlots()
        if let curlOverlay { addSubview(curlOverlay) }
        edgeOverlay.reader = self
        addSubview(edgeOverlay)

        counterPage = makePageView()
        counterHolder.addSubview(counterPage)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override public var isFlipped: Bool { true }

    // MARK: - 打開書與設定

    public func open(book: EPUBBook, root: URL, position: BookPosition?) {
        if let old = self.root, old != root {
            for slot in [current, next, previous] { slot.discardPages() }
            renewCounterPage()
        }
        self.book = book
        self.root = root
        images = nil
        imageCache = nil
        applyColors()
        isVertical = book.hasVerticalWriting
        var pos = position ?? BookPosition(spine: firstLinearSpine(book), offset: 0, fraction: 0)
        if !book.spine.indices.contains(pos.spine) { pos = BookPosition(spine: firstLinearSpine(book), offset: 0, fraction: 0) }
        pendingPosition = pos
        geometry = .zero
        needsLayout = true
        scheduleRelayout(force: true)
    }

    /// 打開一頁一張圖的書（PDF）。book 由 PageBook.book 產生。
    public func open(images new: PageImageSource, book: EPUBBook, firstPageAlone alone: Bool, position: BookPosition?) {
        endZoom()
        if images !== new {
            for slot in [current, next, previous] { slot.discardPages() }
            imageCache = PageImageCache(source: new)
        }
        (images, self.book, firstPageAlone, root, isVertical) = (new, book, alone, nil, false)
        applyColors()
        let page = min(max(position?.offset ?? 0, 0), new.pageCount - 1)
        pendingPosition = BookPosition(spine: 0, offset: page, fraction: 0)
        geometry = .zero
        needsLayout = true
        scheduleRelayout(force: true)
    }

    /// 雙頁而且封面自己一頁：前面多算一頁空的
    var pageShift: Int { images != nil && firstPageAlone && geometry.pagesPerUnit == 2 ? 1 : 0 }

    /// 書重新做過（改了錯字）：在背後排好新的內容再換到前面，停在同一個地方
    public func reopen(book new: EPUBBook, root newRoot: URL, position: BookPosition) {
        guard current.isReady, new.hasVerticalWriting == book?.hasVerticalWriting, new.pageProgression == book?.pageProgression,
              new.spine.indices.contains(position.spine) else {
            open(book: new, root: newRoot, position: position)
            return
        }
        finishTurnImmediately()
        relayoutTask?.cancel()
        countingTask?.cancel()
        book = new
        root = newRoot
        layoutKey += 1
        counts = [:]
        next.discardPages()
        previous.discardPages()
        renewCounterPage()
        applyGeometryFrames()
        let key = layoutKey
        Task { @MainActor [weak self] in
            guard let self else { return }
            let slot = self.previous
            let ok = await self.show(slot, target: .offset(spine: position.spine, offset: position.offset))
            guard key == self.layoutKey else { return }
            guard ok, slot === self.previous else {
                self.open(book: new, root: newRoot, position: position)
                return
            }
            let old = self.current
            self.previous = old
            self.current = slot
            old.discardPages()
            self.next.reset()
            self.resetSlotFrames()
            self.orderSlots()
            self.reportPage()
            self.prepareNeighbors()
            self.startCounting()
        }
    }

    private func renewCounterPage() {
        countingTask?.cancel()
        counterPage.removeFromSuperview()
        counterPage = makePageView()
        counterHolder.addSubview(counterPage)
    }

    public func setAppearance(_ a: ReaderAppearance, theme t: ReaderTheme) {
        let newCSS = ReaderCSS.make(a, theme: t)
        guard a != readerAppearance || t != theme || newCSS != css else { return }
        var sameExceptTurn = a
        sameExceptTurn.turnStyle = readerAppearance.turnStyle
        let onlyStyleOfTurn = sameExceptTurn == readerAppearance && t == theme && newCSS == css
        readerAppearance = a
        theme = t
        css = newCSS
        applyColors()
        if onlyStyleOfTurn {
            if effectiveStyle == .curl {
                for slot in [current, next, previous] where slot.isReady { captureTextures(slot) }
            }
            return
        }
        scheduleRelayout(force: true)
    }

    /// 書頁在左（由左往右翻）；直排書是書脊在右
    public var spineOnLeft: Bool {
        guard let book else { return true }
        if book.pageProgression == .rtl { return false }
        if book.pageProgression == .ltr { return true }
        return !isVertical
    }

    var paperColor: NSColor { NSColor(srgb: theme.paper) }
    /// 書頁底下的顏色：EPUB 的紙鋪滿整個視窗；PDF 看得到桌面
    var stageColor: NSColor { NSColor(srgb: images == nil ? theme.paper : theme.desk) }

    private func applyColors() {
        let paper = stageColor
        layer?.backgroundColor = paper.cgColor
        pagesContainer.layer?.backgroundColor = paper.cgColor
        for slot in [current, next, previous] {
            slot.layer?.backgroundColor = paper.cgColor
            for p in slot.pages { p.paperColor = paper }
        }
        counterPage?.paperColor = paper
    }

    func makePageView() -> BookPageView {
        let v = BookPageView(configuration: configuration, world: world)
        v.delegate = self
        v.paperColor = stageColor
        return v
    }

    private func firstLinearSpine(_ book: EPUBBook) -> Int {
        book.spine.firstIndex { $0.linear } ?? 0
    }

    // MARK: - 版面

    public override func layout() {
        super.layout()
        pagesContainer.frame = bounds
        counterHolder.frame = bounds
        curlOverlay?.frame = bounds
        edgeOverlay.frame = bounds
        if phase == .idle { resetSlotFrames() }
        scheduleRelayout(force: false)
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        scheduleRelayout(force: false)
    }

    private func scheduleRelayout(force: Bool) {
        guard book != nil, bounds.width > 80, bounds.height > 80 else { return }
        let g: ReaderGeometry
        if let images {
            g = ReaderGeometry.make(size: bounds.size, appearance: readerAppearance, pageAspect: images.aspect)
        } else {
            g = ReaderGeometry.make(size: bounds.size, appearance: readerAppearance, vertical: isVertical)
        }
        if !force, g == geometry { return }
        endZoom()
        if g != geometry {
            geometry = g
            applyGeometryFrames()
        }
        relayoutTask?.cancel()
        let delay: UInt64 = inLiveResize ? 250_000_000 : 20_000_000
        relayoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled else { return }
            await self.repaginate()
        }
    }

    func applyGeometryFrames() {
        for slot in [current, next, previous] { layoutSlotPages(slot) }
        counterPage.frame = CGRect(origin: .zero, size: geometry.pageSize)
        counterPage.textRect = geometry.textRects[0]
        counterPage.needsLayout = true
    }

    func layoutSlotPages(_ slot: PageSlot) {
        let m = geometry.pagesPerUnit
        for (i, page) in slot.pages.enumerated() {
            // pages[0] 是排前面的那頁：由左往右的書在左邊，由右往左的書在右邊
            let visual = m == 1 ? 0 : (spineOnLeft ? i : 1 - i)
            guard visual < geometry.pageRects.count else { continue }
            page.frame = geometry.pageRects[visual]
            page.textRect = geometry.textRects[visual]
            page.needsLayout = true
        }
    }

    func resetSlotFrames() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in [current, next, previous] {
            slot.frame = pagesContainer.bounds
            slot.alphaValue = 1
        }
        CATransaction.commit()
    }

    /// 疊放順序：目前在最上面，要翻過去的那個在它下面。
    /// 用圖層的 zPosition 排，不把 view 拿下來再放回去（WKWebView 離開視窗會暫停繪製）；
    /// 點擊一律交給目前的位置（SlotContainerView.hitTest）。
    func orderSlots(target: PageSlot? = nil) {
        let t = target ?? next
        let other = t === next ? previous : next
        other.layer?.zPosition = 0
        t.layer?.zPosition = 1
        current.layer?.zPosition = 2
    }

    private func currentPosition() -> BookPosition? {
        guard current.isReady, let u = current.unit, let info = current.pages.first?.info else { return nil }
        if images != nil { return lastState?.position }
        let f = u.pageCount > 0 ? Double(info.page) / Double(u.pageCount) : 0
        return BookPosition(spine: u.spine, offset: info.offset, fraction: f)
    }

    /// 重新分頁：記住目前那個字，排好後回到同一個字所在的頁
    private func repaginate() async {
        guard let book else { return }
        let pos = pendingPosition ?? currentPosition() ?? lastState?.position
            ?? BookPosition(spine: firstLinearSpine(book), offset: 0, fraction: 0)
        pendingPosition = nil
        finishTurnImmediately()
        layoutKey += 1
        let key = layoutKey
        counts = [:]
        countingTask?.cancel()
        for slot in [current, next, previous] {
            slot.reset()
            slot.pages.forEach { $0.invalidateLayout() }
        }
        counterPage.invalidateLayout()
        applyGeometryFrames()
        let ok = await show(current, target: .offset(spine: pos.spine, offset: pos.offset))
        guard key == layoutKey else { return }
        guard ok else {
            pendingPosition = pos
            delegate?.readerView(self, didFail: "這一章無法顯示")
            return
        }
        reportPage()
        prepareNeighbors()
        startCounting()
    }

    // MARK: - 載入每個位置

    @discardableResult
    func show(_ slot: PageSlot, target: SlotTarget) async -> Bool {
        guard let task = startShow(slot, target: target) else { return false }
        return await task.value
    }

    /// 開始排版；舊內容立刻作廢（連續翻頁時才不會翻到還沒換掉的舊頁）
    @discardableResult
    func startShow(_ slot: PageSlot, target: SlotTarget) -> Task<Bool, Never>? {
        if let images { return startShowImages(slot, target: target, images) }
        guard let book, let root, book.spine.indices.contains(target.spine) else { return nil }
        slot.reset()
        let gen = slot.generation
        let m = geometry.pagesPerUnit
        let spine = target.spine
        slot.ensurePages(m) { makePageView() }
        layoutSlotPages(slot)
        slot.layoutSubtreeIfNeeded()
        let url = root.appendingPathComponent(book.spine[spine].path)
        let css = self.css
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            let lead = slot.pages[0]
            lead.setBlank(false)
            guard await lead.load(spine: spine, url: url, readAccess: root), gen == slot.generation else { return false }
            guard var info = await lead.apply(css: css, target: target.pageTarget(per: m)), gen == slot.generation
            else { return false }
            self.noteCount(spine: spine, count: info.count)
            self.noteVertical(info.vertical)
            let index = info.page / m
            if index * m != info.page, let fixed = await lead.go(.page(index * m)) { info = fixed }
            guard gen == slot.generation else { return false }
            if m == 2, slot.pages.count > 1 {
                let trail = slot.pages[1]
                let p2 = index * 2 + 1
                if p2 < info.count {
                    trail.setBlank(false)
                    guard await trail.load(spine: spine, url: url, readAccess: root), gen == slot.generation else { return false }
                    _ = await trail.apply(css: css, target: .page(p2))
                } else {
                    trail.setBlank(true)
                }
            }
            // 等的時候標記可能又變了：畫到最新的一版為止
            while gen == slot.generation, let page = slot.pages.first(where: { !$0.isBlank && $0.info != nil && $0.marksRevision != self.marksRevision }) {
                let before = self.marksRevision
                await page.setMarks(self.marks[spine] ?? [], revision: before)
                if page.marksRevision != before { break }
            }
            guard gen == slot.generation else { return false }
            slot.unit = PageUnit(spine: spine, index: index, pageCount: info.count)
            slot.isReady = true
            self.updateRibbon(slot)
            if self.effectiveStyle == .curl { self.captureTextures(slot) }
            return true
        }
        slot.task = task
        return task
    }

    /// PDF：把這個位置的書頁畫成剛好大小的圖
    private func startShowImages(_ slot: PageSlot, target: SlotTarget, _ source: PageImageSource) -> Task<Bool, Never>? {
        guard let cache = imageCache else { return nil }
        slot.reset()
        let gen = slot.generation, m = geometry.pagesPerUnit, shift = pageShift, total = source.pageCount
        let count = total + shift
        let wanted: Int
        switch target.pageTarget(per: m) {
        case .page(let p): wanted = p
        case .last: wanted = count - 1
        case .offset(let o): wanted = o + shift
        case .fraction(let f): wanted = Int(f * Double(total)) + shift
        case .fragment(let id): wanted = (PageBook.page(fragment: id) ?? 0) + shift
        }
        let index = min(max(wanted, 0), count - 1) / m
        slot.ensurePages(m) { makePageView() }
        layoutSlotPages(slot)
        slot.layoutSubtreeIfNeeded()
        var jobs: [(page: BookPageView, number: Int, style: PageImageStyle)] = []
        for (i, page) in slot.pages.enumerated() {
            let k = index * m + i - shift
            let exists = k >= 0 && k < total
            let at = min(max(k, 0), total - 1)
            page.prepareImage(exists: exists, info: PageInfo(count: count, page: index * m + i, offset: at, end: exists ? at + 1 : at, source: at + 1))
            if exists { jobs.append((page, k, imageStyle(side: i))) }
        }
        let scale = window?.backingScaleFactor ?? 2
        let w = Int((geometry.pageSize.width * scale).rounded()), h = Int((geometry.pageSize.height * scale).rounded())
        let task = Task<Bool, Never> { @MainActor [weak self] in
            // 兩頁一起畫
            let drawing = jobs.map { job in Task { @MainActor in await cache.image(page: job.number, width: w, height: h, style: job.style) } }
            for (job, d) in zip(jobs, drawing) {
                guard let image = await d.value, gen == slot.generation else { return false }
                job.page.setImage(image)
            }
            guard let self, gen == slot.generation else { return false }
            slot.unit = PageUnit(spine: 0, index: index, pageCount: count)
            slot.isReady = true
            self.updateRibbon(slot)
            if self.effectiveStyle == .curl { self.captureTextures(slot) }
            return true
        }
        slot.task = task
        return task
    }

    /// 第 i 頁（0 是排前面的那頁）的樣子：書脊在哪一邊
    func imageStyle(side i: Int) -> PageImageStyle {
        let spine: PageImageStyle.Spine = geometry.pagesPerUnit == 1 ? .none : ((i == 0) == spineOnLeft ? .right : .left)
        return PageImageStyle(theme: theme, inverts: readerAppearance.invertsPages, spine: spine)
    }

    /// 放大看時重畫得更清楚
    func zoomedImage(page: Int, width: Int, height: Int, side: Int) async -> CGImage? {
        guard let images else { return nil }
        let style = imageStyle(side: side)
        return await Task.detached(priority: .userInitiated) { PagePainter.image(images, page: page, width: width, height: height, style: style) }.value
    }

    private func noteCount(spine: Int, count: Int) {
        counts[spine] = count
    }

    /// 書目資料沒說是直排、實際排出來卻是直排：改成直排的版面，重排一次。
    /// 只會由橫改直，不會改回來：橫直混排的書才不會一直來回重排。
    private func noteVertical(_ v: Bool) {
        guard v, !isVertical else { return }
        isVertical = true
        geometry = .zero
        scheduleRelayout(force: true)
    }

    func nextTarget(after u: PageUnit) -> SlotTarget? {
        guard let book else { return nil }
        let m = geometry.pagesPerUnit
        if !u.isLast(per: m) { return .unit(spine: u.spine, index: u.index + 1) }
        var s = u.spine + 1
        while s < book.spine.count {
            if book.spine[s].linear { return .unit(spine: s, index: 0) }
            s += 1
        }
        return nil
    }

    func previousTarget(before u: PageUnit) -> SlotTarget? {
        guard let book else { return nil }
        if u.index > 0 { return .unit(spine: u.spine, index: u.index - 1) }
        var s = u.spine - 1
        while s >= 0 {
            if book.spine[s].linear { return .lastUnit(spine: s) }
            s -= 1
        }
        return nil
    }

    func prepareNeighbors() {
        guard let u = current.unit else { return }
        let m = geometry.pagesPerUnit
        for (slot, target) in [(next, nextTarget(after: u)), (previous, previousTarget(before: u))] {
            if let t = target {
                if !slot.matches(t, per: m) {
                    startShow(slot, target: t)
                }
            } else {
                slot.reset()
                slot.isEmptyEnd = true
                slot.pages.forEach { $0.setBlank(true) }
            }
        }
    }

    /// 翻頁完成：把下一個（或上一個）換成目前
    func rotate(_ dir: TurnDirection) {
        let old = current
        if dir == .next {
            current = next
            next = previous
            previous = old
        } else {
            current = previous
            previous = next
            next = old
        }
        resetSlotFrames()
        orderSlots()
        reportPage()
        prepareNeighbors()
    }

    // MARK: - 跳頁

    /// 跳到指定位置：在背後的位置排好，再換到前面，不會閃
    func jump(to target: SlotTarget) async {
        endZoom()
        finishTurnImmediately()
        let slot = previous
        guard await show(slot, target: target) else { return }
        guard slot === previous else { return }
        previous = current
        current = slot
        resetSlotFrames()
        orderSlots()
        reportPage()
        prepareNeighbors()
    }

    public func go(to position: BookPosition) {
        Task { await jump(to: .offset(spine: position.spine, offset: position.offset)) }
    }

    public func go(toSpine spine: Int, fragment: String?) {
        guard let book, book.spine.indices.contains(spine) else { return }
        let target: SlotTarget = fragment.map { .fragment(spine: spine, id: $0) } ?? .unit(spine: spine, index: 0)
        Task { await jump(to: target) }
    }

    public func go(to entry: TOCEntry) {
        guard let s = entry.spineIndex else { return }
        go(toSpine: s, fragment: entry.fragment)
    }

    /// 跳到全書第幾頁（從 1 開始）；頁數還沒算好時不動
    public func go(toGlobalPage g: Int) {
        guard let book else { return }
        if images != nil {
            Task { await jump(to: .offset(spine: 0, offset: g - 1)) }
            return
        }
        var before = 0
        for (i, item) in book.spine.enumerated() where item.linear {
            guard let c = counts[i] else { return }
            if g <= before + c {
                let page = g - before - 1
                Task { await jump(to: .unit(spine: i, index: page / geometry.pagesPerUnit)) }
                return
            }
            before += c
        }
    }

    // MARK: - 頁碼

    private func globalPage(spine: Int, page: Int) -> (page: Int, total: Int)? {
        guard let book else { return nil }
        var total = 0, before = 0
        for (i, item) in book.spine.enumerated() where item.linear {
            guard let c = counts[i] else { return nil }
            if i < spine { before += c }
            total += c
        }
        return (before + page + 1, total)
    }

    func reportPage() {
        guard current.isReady, let u = current.unit, let info = current.pages.first?.info else { return }
        if let images { reportImagePage(u, total: images.pageCount); return }
        let m = geometry.pagesPerUnit
        let lead = u.index * m
        let shown = min(m, max(1, u.pageCount - lead))
        let g = globalPage(spine: u.spine, page: lead)
        let f = u.pageCount > 0 ? Double(lead) / Double(u.pageCount) : 0
        let state = ReaderPageState(
            spine: u.spine, pageInChapter: lead, pagesInChapter: u.pageCount, pagesShown: shown,
            endOffset: endOffset(current) ?? info.end, sourcePage: info.source,
            globalPage: g?.page, totalPages: g?.total,
            position: BookPosition(spine: u.spine, offset: info.offset, fraction: f),
            isAtStart: previousTarget(before: u) == nil, isAtEnd: nextTarget(after: u) == nil)
        lastState = state
        stateSerial += 1
        delegate?.readerView(self, didShow: state)
    }

    private func reportImagePage(_ u: PageUnit, total: Int) {
        let shown = current.pages.filter { !$0.isBlank }.compactMap(\.info)
        guard let first = shown.map(\.offset).min(), let end = shown.map(\.end).max() else { return }
        let state = ReaderPageState(
            spine: 0, pageInChapter: first, pagesInChapter: total, pagesShown: shown.count, endOffset: end, sourcePage: first + 1,
            globalPage: first + 1, totalPages: total, position: BookPosition(spine: 0, offset: first, fraction: Double(first) / Double(max(total, 1))),
            isAtStart: previousTarget(before: u) == nil, isAtEnd: nextTarget(after: u) == nil)
        lastState = state
        stateSerial += 1
        delegate?.readerView(self, didShow: state)
    }

    private func startCounting() {
        countingTask?.cancel()
        if let images { counts = [0: images.pageCount]; return }
        guard let book, let root else { return }
        let key = layoutKey
        let css = self.css
        countingTask = Task { @MainActor [weak self] in
            for (i, item) in book.spine.enumerated() where item.linear {
                guard let self, !Task.isCancelled, key == self.layoutKey else { return }
                if self.counts[i] != nil { continue }
                let url = root.appendingPathComponent(item.path)
                var count = 1
                if await self.counterPage.load(spine: i, url: url, readAccess: root),
                   let info = await self.counterPage.apply(css: css, target: .page(0)) {
                    count = info.count
                }
                guard !Task.isCancelled, key == self.layoutKey else { return }
                self.counts[i] = count
            }
            guard let self, key == self.layoutKey else { return }
            self.reportPage()
        }
    }

    /// 頁數都算好了沒（自動測試用）
    public var pageCountsComplete: Bool {
        guard let book else { return false }
        return book.spine.indices.allSatisfy { !book.spine[$0].linear || counts[$0] != nil }
    }

    public var isIdle: Bool { phase == .idle && current.isReady && !waitingForSlot }

    /// 目前這頁的排版資訊（自動測試用）
    public var currentPageInfo: PageInfo? { current.pages.first?.info }

    /// 目前的書頁都套用了閱讀器的樣式（自動測試用）
    public func isStyled() async -> Bool {
        for p in current.pages where !p.isBlank {
            if !(await p.isStyled()) { return false }
        }
        return true
    }

    /// 等所有書頁畫好（自動測試拍照前用）
    public func waitForPaint() async {
        for p in current.pages { await p.waitForPaint() }
    }

    // MARK: - 螢光筆、搜尋標示、書籤

    /// 換上新的筆記。find 是搜尋跳過去的那一筆，另外用橘色標示。
    public func setNotes(_ notes: ReadingNotes, find: SearchHit?) {
        var newMarks: [Int: [PageMark]] = [:]
        for h in notes.highlights {
            newMarks[h.spine, default: []].append(PageMark(id: h.id, start: h.start, end: h.end,
                                                           name: ReaderCSS.markName(h.color, hasNote: !h.note.isEmpty)))
        }
        if let find { newMarks[find.spine, default: []].append(PageMark(id: "", start: find.start, end: find.end, name: ReaderCSS.findName)) }
        let newBookmarks = Dictionary(grouping: notes.bookmarks, by: \.spine).mapValues { $0.map(\.offset) }
        let marksChanged = newMarks != marks
        guard marksChanged || newBookmarks != bookmarks else { return }
        marks = newMarks
        bookmarks = newBookmarks
        if marksChanged { marksRevision += 1 }
        for slot in [current, next, previous] where slot.isReady {
            let gen = slot.generation, revision = marksRevision
            let ribbonChanged = updateRibbon(slot)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if marksChanged {
                    for page in slot.pages where !page.isBlank {
                        await page.setMarks(self.marks[page.spine ?? -1] ?? [], revision: revision)
                    }
                }
                guard gen == slot.generation, marksChanged || ribbonChanged else { return }
                self.recapture(slot)
            }
        }
    }

    /// 書頁的樣子變了：仿真翻頁用的圖重拍。正在翻頁時等翻完。
    func recapture(_ slot: PageSlot) {
        guard slot.isReady, effectiveStyle == .curl else { return }
        if phase != .idle { needsRecapture = true; return }
        slot.forgetTextures()
        captureTextures(slot)
    }

    private func endOffset(_ slot: PageSlot) -> Int? { slot.pages.last { !$0.isBlank && $0.info != nil }?.info?.end }

    /// 這個畫面有書籤就在右邊那頁畫緞帶。回傳有沒有變。
    @discardableResult
    private func updateRibbon(_ slot: PageSlot) -> Bool {
        guard let u = slot.unit, let start = slot.pages.first?.info?.offset else { return false }
        let range = start ..< max(endOffset(slot) ?? start, start + 1)
        let has = (bookmarks[u.spine] ?? []).contains { range.contains($0) }
        var rightmost = slot.pages.count == 2 && spineOnLeft ? 1 : 0
        // PDF 的那一邊可能沒有紙（封面自己一頁）：畫在另一頁
        if images != nil, slot.pages.count == 2, slot.pages[rightmost].isBlank { rightmost = 1 - rightmost }
        var changed = false
        for (i, page) in slot.pages.enumerated() where page.hasRibbon != (has && i == rightmost) {
            page.hasRibbon = has && i == rightmost
            changed = true
        }
        return changed
    }

    /// 這一點是不是在書頁的文字區裡（那裡的滑鼠交給書頁，用來選字）
    func isOverText(_ p: CGPoint) -> Bool {
        guard images == nil else { return false }
        return current.pages.contains { page in
            !page.isBlank && page.textRect.offsetBy(dx: page.frame.minX, dy: page.frame.minY).contains(p)
        }
    }

    /// 選單剛關掉：關選單的那一下點擊，不要又翻了頁
    public func ignoreTapsBriefly() { ignoreTapsUntil = CACurrentMediaTime() + 0.4 }

    /// 系統的「查詢」小視窗。rect 是文字在這個 view 裡的外框。
    public func lookUp(_ text: String, at rect: CGRect) {
        let word = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 16)])
        showDefinition(for: word, at: CGPoint(x: rect.minX, y: min(rect.maxY, rect.minY + 20)))
    }

    public func clearSelection() {
        let pages = current.pages
        Task { @MainActor in
            for p in pages { await p.clearSelection() }
        }
    }

    /// 自動測試用：在目前的畫面選取一段文字；回傳選到的字
    public func select(_ start: Int, _ end: Int) async -> String? {
        for p in current.pages where !p.isBlank {
            if let i = p.info, i.offset <= start, start < i.end { return await p.select(start, end) }
        }
        return nil
    }

    /// 自動測試用：一段文字在這個 view 裡的外框
    public func box(_ start: Int, _ end: Int) async -> CGRect? {
        for p in current.pages where !p.isBlank {
            if let i = p.info, i.offset <= start, start < i.end, let b = await p.box(start, end) { return convert(b, from: p) }
        }
        return nil
    }

    /// 自動測試用：這台 Mac 的 WebKit 能不能畫螢光筆
    public var marksWork: Bool { current.pages.allSatisfy { $0.isBlank || $0.marksWork } }

    /// 自動測試用：目前的畫面有沒有書籤緞帶
    public var showsRibbon: Bool { current.pages.contains { $0.hasRibbon } }

    // MARK: - 點擊與連結

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "selection" || type == "mark" {
            guard phase == .idle, let s = PageSelection(body),
                  let page = current.pages.first(where: { $0.webView === message.webView }), let spine = page.spine else { return }
            let r = s.rect.offsetBy(dx: page.webView.frame.minX, dy: page.webView.frame.minY)
            delegate?.readerView(self, didSelect: ReaderSelection(spine: spine, start: s.start, end: s.end, text: s.text, markID: s.markID,
                                                                  sourcePage: s.sourcePage, rect: convert(r, from: page)))
            return
        }
        if type == "tap", let x = body["x"] as? Double, let y = body["y"] as? Double {
            for slot in [current] {
                for page in slot.pages where page.webView === message.webView {
                    page.handleTap(x: x, y: y)
                }
            }
        }
    }

    /// 書頁區的圖（自動測試用）
    public func snapshot() async -> CGImage? {
        let scale = window?.backingScaleFactor ?? 2
        let size = bounds.size
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(stageColor.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        for page in current.pages {
            guard let img = await page.snapshot() else { continue }
            let r = page.frame
            ctx.draw(img, in: CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height))
        }
        return ctx.makeImage()
    }

    public override func magnify(with event: NSEvent) {
        if canZoom { pinched(event) } else { super.magnify(with: event) }
    }

    public override func smartMagnify(with event: NSEvent) {
        if canZoom { doubleTapped(event) } else { super.smartMagnify(with: event) }
    }

    /// 換到不同解析度的螢幕：書頁圖要重拍
    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if images != nil {
            // 書頁圖是照螢幕的解析度畫的：重畫
            scheduleRelayout(force: true)
            return
        }
        for slot in [current, next, previous] {
            slot.forgetTextures()
            if slot.isReady, effectiveStyle == .curl { captureTextures(slot) }
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitors()
            window?.acceptsMouseMovedEvents = true
        } else {
            removeMonitors()
            turnLink?.invalidate()
            turnLink = nil
            countingTask?.cancel()
        }
    }

    /// 工具列顯示時，視窗左上角的紅黃綠按鈕一起出現
    public func setWindowButtonsVisible(_ visible: Bool) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let container = window.standardWindowButton(.closeButton)?.superview
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            container?.animator().alphaValue = visible ? 1 : 0
        }
    }
}

extension ReaderView: BookPageViewDelegate {
    func pageView(_ view: BookPageView, didTapAt point: CGPoint) {
        guard CACurrentMediaTime() > ignoreTapsUntil else { return }
        let p = convert(point, from: view)
        if edgeOverlay.isInHotZone(p) {
            edgeClick(at: p)
        } else {
            delegate?.readerViewDidTapCenter(self)
        }
    }

    func pageView(_ view: BookPageView, didActivateLink url: URL) {
        guard let book, let root else { return }
        if url.isFileURL {
            let rootPath = root.standardizedFileURL.path
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath) else { return }
            var rel = String(path.dropFirst(rootPath.count))
            while rel.hasPrefix("/") { rel.removeFirst() }
            rel = rel.removingPercentEncoding ?? rel
            if let s = book.spineIndex(of: rel) {
                go(toSpine: s, fragment: url.fragment)
            }
        } else if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
        }
    }

    func pageViewContentProcessDidTerminate(_ view: BookPageView) {
        // 網頁程序當掉了：重新排一次
        geometry = .zero
        scheduleRelayout(force: true)
    }
}

/// 放三個位置的容器：點擊只交給目前顯示的那個
@MainActor
final class SlotContainerView: NSView {
    weak var reader: ReaderView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let cur = reader?.current else { return nil }
        let p = convert(point, from: superview)
        guard bounds.contains(p) else { return nil }
        return cur.hitTest(p)
    }
}

/// 不接收任何點擊的 view（放在背景算頁數的書頁）
@MainActor
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSColor {
    convenience init(srgb c: ReaderRGB) {
        self.init(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1)
    }
}
