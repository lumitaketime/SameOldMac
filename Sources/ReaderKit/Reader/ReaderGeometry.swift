import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// 閱讀視窗的版面：單頁或雙頁、每頁的位置、文字區（扣掉邊界）。
public struct ReaderGeometry: Equatable, Sendable {
    public var size: CGSize
    /// 1：單頁；2：雙頁
    public var pagesPerUnit: Int
    /// 每頁的位置，由左到右（原點在左上）
    public var pageRects: [CGRect]
    /// 每頁的文字區，以那一頁自己的左上角為原點
    public var textRects: [CGRect]

    public static let zero = ReaderGeometry(size: .zero, pagesPerUnit: 1, pageRects: [.zero], textRects: [.zero])

    public var pageSize: CGSize { pageRects.first?.size ?? .zero }
    public var textSize: CGSize { textRects.first?.size ?? .zero }

    /// 視窗夠寬（而且比例夠扁）時自動雙頁
    public static func wantsSpread(size: CGSize, layout: LayoutMode) -> Bool {
        switch layout {
        case .single: return false
        case .spread: return size.width >= 560
        case .auto: return size.width >= 900 && size.width >= size.height * 1.2
        }
    }

    public static func make(size: CGSize, appearance a: ReaderAppearance, vertical: Bool) -> ReaderGeometry {
        let w = max(size.width.rounded(.down), 1), h = max(size.height.rounded(.down), 1)
        let spread = wantsSpread(size: CGSize(width: w, height: h), layout: a.layout)
        let m = spread ? 2 : 1
        let pageW = spread ? (w / 2).rounded(.down) : w
        let r = min(max(a.margin, ReaderAppearance.marginRange.lowerBound), ReaderAppearance.marginRange.upperBound)

        // 上下留白跟著邊界一起變，但要放得下工具列和頁碼
        var side = max(max(10, 330 * r), pageW * r)
        var top = max(54.0, h * (0.06 + (r - 0.055) * 0.46))
        var bottom = max(46.0, h * (0.055 + (r - 0.055) * 0.46))

        // 單頁而且很寬時，橫排的一行不要太長：最多大約 38 個字
        if !spread, !vertical {
            let cap = a.fontSize * 38
            let textW = pageW - side * 2
            if textW > cap { side += (textW - cap) / 2 }
        }
        // 直排的一行（由上到下）也不要太長
        if vertical {
            let cap = a.fontSize * 40
            let textH = h - top - bottom
            if textH > cap {
                let extra = (textH - cap) / 2
                top += extra
                bottom += extra
            }
        }

        var pages: [CGRect] = []
        var texts: [CGRect] = []
        for i in 0 ..< m {
            let x = CGFloat(i) * pageW   // 兩頁在書脊剛好相接（視窗寬是奇數時，最右邊留 1 點紙色）
            pages.append(CGRect(x: x, y: 0, width: pageW, height: h))
            let tw = max(40, (pageW - side * 2).rounded(.down))
            let th = max(40, (h - top - bottom).rounded(.down))
            texts.append(CGRect(x: ((pageW - tw) / 2).rounded(.down), y: top.rounded(.down), width: tw, height: th))
        }
        return ReaderGeometry(size: CGSize(width: w, height: h), pagesPerUnit: m, pageRects: pages, textRects: texts)
    }

    /// PDF：書頁照原來的比例放在中間，雙頁在書脊相接。aspect 是寬／高。
    public static func make(size: CGSize, appearance a: ReaderAppearance, pageAspect aspect: Double) -> ReaderGeometry {
        let w = max(size.width.rounded(.down), 1), h = max(size.height.rounded(.down), 1)
        // 橫式的頁面（投影片）自動時一次一頁
        let spread = a.layout == .auto && aspect > 1.15 ? false : wantsSpread(size: CGSize(width: w, height: h), layout: a.layout)
        let m = spread ? 2 : 1
        let r = min(max(a.margin, ReaderAppearance.marginRange.lowerBound), ReaderAppearance.marginRange.upperBound)
        let pad = min(6 + (r - 0.02) * 520, min(w, h) * 0.2)
        // 下面要放得下頁碼
        let bottom = max(pad, 30)
        let maxH = max(h - pad - bottom, 40), maxW = max((w - pad * 2) / CGFloat(m), 30)
        let ratio = CGFloat(min(max(aspect, 0.2), 5))
        let pageH = min(maxH, maxW / ratio).rounded(.down)
        let pageW = max((pageH * ratio).rounded(.down), 20)
        let x0 = ((w - pageW * CGFloat(m)) / 2).rounded(.down), y0 = (pad + (maxH - pageH) / 2).rounded(.down)
        let pages = (0 ..< m).map { CGRect(x: x0 + CGFloat($0) * pageW, y: y0, width: pageW, height: pageH) }
        return ReaderGeometry(size: CGSize(width: w, height: h), pagesPerUnit: m, pageRects: pages,
                              textRects: pages.map { CGRect(origin: .zero, size: $0.size) })
    }
}
