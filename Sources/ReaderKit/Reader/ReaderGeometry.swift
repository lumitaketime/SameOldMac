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
        let level = min(max(a.margin, 0), 2)

        var side = max([18.0, 28.0, 44.0][level], pageW * [0.055, 0.085, 0.12][level])
        var top = max(54.0, h * [0.06, 0.075, 0.09][level])
        var bottom = max(46.0, h * [0.055, 0.07, 0.085][level])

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
}
