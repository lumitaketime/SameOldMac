import AppKit
import Metal
import WebKit

/// 章內第幾個「翻頁單位」：單頁模式一頁一個單位，雙頁模式兩頁一個單位
struct PageUnit: Equatable {
    var spine: Int
    var index: Int
    /// 這一章共幾頁（不是幾個單位）
    var pageCount: Int

    func pages(per m: Int) -> Range<Int> { (index * m) ..< (index * m + m) }
    func isLast(per m: Int) -> Bool { (index + 1) * m >= pageCount }
}

/// 一個位置要顯示哪裡
enum SlotTarget: Equatable {
    case unit(spine: Int, index: Int)
    case lastUnit(spine: Int)
    case offset(spine: Int, offset: Int)
    case fraction(spine: Int, fraction: Double)
    case fragment(spine: Int, id: String)

    var spine: Int {
        switch self {
        case .unit(let s, _), .lastUnit(let s), .offset(let s, _), .fraction(let s, _), .fragment(let s, _): return s
        }
    }

    func pageTarget(per m: Int) -> PageTarget {
        switch self {
        case .unit(_, let i): return .page(i * m)
        case .lastUnit: return .last
        case .offset(_, let o): return .offset(o)
        case .fraction(_, let f): return .fraction(f)
        case .fragment(_, let id): return .fragment(id)
        }
    }
}

/// 一個跨頁（或單頁）：裝 1～2 個 BookPageView。閱讀視窗同時有三個：目前、下一個、上一個。
@MainActor
final class PageSlot: NSView {
    private(set) var pages: [BookPageView] = []
    var unit: PageUnit?
    var isReady = false
    var generation = 0
    var task: Task<Bool, Never>?
    /// 仿真翻頁用的書頁圖，和 pages 同順序；還沒拍好時是空的
    var textures: [MTLTexture] = []
    var textureTask: Task<Bool, Never>?
    /// 每重拍一次就加一；舊的那一次拍完了也不算
    private(set) var textureSerial = 0
    /// 已經是書的開頭或結尾，沒有內容
    var isEmptyEnd = false
    let name: String

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func ensurePages(_ count: Int, make: () -> BookPageView) {
        while pages.count < count {
            let p = make()
            pages.append(p)
            addSubview(p)
        }
        while pages.count > count {
            pages.removeLast().removeFromSuperview()
        }
    }

    /// 換了一本書：WKWebView 只認得第一次載入時允許的資料夾，要整個重做
    func discardPages() {
        reset()
        pages.forEach { $0.removeFromSuperview() }
        pages = []
    }

    func matches(_ target: SlotTarget, per m: Int) -> Bool {
        guard isReady, let u = unit else { return false }
        switch target {
        case .unit(let s, let i): return u.spine == s && u.index == i
        case .lastUnit(let s): return u.spine == s && u.isLast(per: m)
        default: return false
        }
    }

    func reset() {
        generation += 1
        task?.cancel()
        task = nil
        forgetTextures()
        unit = nil
        isReady = false
        isEmptyEnd = false
    }

    /// 書頁的樣子變了（畫了螢光筆、換了螢幕）：書頁圖要重拍
    func forgetTextures() {
        textureSerial += 1
        textureTask?.cancel()
        textureTask = nil
        textures = []
    }

    /// 等這個位置準備好；最多等 timeout 秒
    func waitReady(timeout: Double) async -> Bool {
        if isReady { return true }
        guard let t = task else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        let result = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask { await t.value }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        return result && isReady
    }
}
