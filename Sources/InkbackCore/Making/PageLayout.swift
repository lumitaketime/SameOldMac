import Foundation

public enum TextOrientation: String, Codable, Sendable {
    case horizontal, vertical
}

/// 一個文字區塊
public struct TextBlock: Sendable {
    public var rect: PixelRect
    public var orientation: TextOrientation
}

/// 一頁的版面：文字區塊（依閱讀順序）、圖片區塊、字的大小
public struct PageLayout: Sendable {
    public var size: PixelRect
    public var charSize: Double
    public var orientation: TextOrientation
    /// 方向是看版面判斷出來的；false 表示看不出來，沿用全書的方向
    public var orientationIsCertain: Bool
    public var blocks: [TextBlock]
    public var pictures: [PixelRect]
    /// 墨點佔整頁的比例
    public var inkRatio: Double

    public var pictureRatio: Double {
        size.area == 0 ? 0 : Double(pictures.reduce(0) { $0 + $1.area }) / Double(size.area)
    }
}

/// M2：版面與方向判斷。只看像素，不需要系統框架，在 Linux 也能測試。
public struct LayoutAnalyzer {
    /// 看不出方向時採用的方向（全書多數頁的方向，或使用者指定）
    public var fallback: TextOrientation
    /// 使用者指定方向時，不自動判斷
    public var forced: TextOrientation?

    public init(fallback: TextOrientation = .horizontal, forced: TextOrientation? = nil) {
        self.fallback = forced ?? fallback
        self.forced = forced
    }

    public func analyze(_ image: GrayImage) -> PageLayout {
        prepare(image).layout
    }

    struct Prepared {
        var layout: PageLayout
        /// 只留下文字的二值圖（圖片、框線、欄線、私名號已移除）
        var ink: InkMap
        /// 擦掉污點和框線的灰階圖
        var clean: GrayImage
        /// 移除的細直線（私名號、界欄、直排的破折號），切欄之後再決定要不要放回
        var thinLines: [InkComponent]
        var map: ComponentMap
        var threshold: UInt8
    }

    /// 「！」「？」下面那一點很小，不能當成污點：正上方緊接著一筆瘦長的筆畫
    private func isMarkDot(_ dot: InkComponent, _ all: [InkComponent], _ cs: Double) -> Bool {
        guard dot.area >= 3 else { return false }
        let x = Double(dot.rect.x) + Double(dot.rect.w) / 2
        return all.contains { c in
            let gap = Double(dot.rect.y - c.rect.maxY)
            return gap >= 0 && gap < 0.35 * cs && Double(c.rect.w) < 0.65 * cs && Double(c.rect.h) > 0.25 * cs && Double(c.rect.h) < 0.95 * cs
                && abs(Double(c.rect.x) + Double(c.rect.w) / 2 - x) < 0.25 * cs
        }
    }

    func prepare(_ image: GrayImage) -> Prepared {
        let hist = image.histogram
        let threshold = GrayImage.threshold(hist)
        var ink = InkMap(image, threshold: threshold)
        let W = image.width, H = image.height
        let total = ink.bits.reduce(0) { $0 + Int($1) }
        let map = ComponentMap(ink)

        // 字的大小：排除雜點和大塊的圖之後，連在一起的墨塊的第 85 百分位
        let limit = Double(max(W, H)) / 10
        let sizes = map.components.map { max($0.rect.w, $0.rect.h) }
            .filter { $0 >= 6 && Double($0) <= limit }.sorted()
        let charSize = sizes.isEmpty ? Double(H) / 45 : max(8, Double(sizes[min(sizes.count - 1, sizes.count * 85 / 100)]) * 1.08)

        // 圖片：很密的大區域，或很大的墨塊
        var pictures = pictureRegions(image: image, ink: ink, map: map, charSize: charSize)
        var removed = Set<Int32>()
        var thin: [InkComponent] = []
        for c in map.components {
            let r = c.rect
            let density = Double(c.area) / Double(max(1, r.area))
            let bigFrame = (Double(r.w) > 5 * charSize && Double(r.h) > 5 * charSize) && density < 0.15
            let rule = Double(r.w) > 6 * charSize && Double(r.h) < 0.3 * charSize       // 橫線
            let speck = r.w <= 2 && r.h <= 2 && charSize > 16 && !isMarkDot(c, map.components, charSize)     // 污點
            if bigFrame || rule || speck {
                removed.insert(c.label)
            } else if Double(r.w) <= max(3, 0.2 * charSize), Double(r.h) >= 0.6 * charSize, r.h >= 4 * r.w {
                thin.append(c)
                removed.insert(c.label)
            } else if Double(r.w) <= 0.32 * charSize, Double(r.h) >= 1.6 * charSize {
                thin.append(c)          // 波浪形的書名號
                removed.insert(c.label)
            }
        }
        map.paint(removed, value: 0, on: &ink)
        // 給文字辨識用的圖：污點和框線塗白，細直線先留著
        var clean = image
        map.whiten(removed.subtracting(thin.map(\.label)), on: &clean)
        // 掃描的黑邊
        let border = blackBorders(ink)
        for b in border { ink.clear(b) }
        pictures = pictures.filter { p in !border.contains { $0.intersection(p).area > p.area / 2 } }
        for p in pictures { ink.clear(p) }

        // 切區塊
        let full = PixelRect(x: 0, y: 0, w: W, h: H)
        var leaves: [PixelRect] = []
        // 先切一次，用面積最大的幾塊判斷方向；閱讀順序要知道方向才能排
        split(ink, full, charSize: charSize, rightToLeft: false, depth: 0, into: &leaves)
        var votes = 0.0
        for leaf in leaves {
            guard let o = orientation(of: leaf, ink: ink, charSize: charSize) else { continue }
            votes += (o == .horizontal ? 1 : -1) * Double(leaf.area)
        }
        let area = Double(leaves.reduce(0) { $0 + $1.area })
        let certain = area > 0 && abs(votes) > 0.3 * area
        let pageOrientation = forced ?? (certain ? (votes > 0 ? .horizontal : .vertical) : fallback)
        if pageOrientation == .vertical {
            leaves = []
            split(ink, full, charSize: charSize, rightToLeft: true, depth: 0, into: &leaves)
        }
        let blocks = leaves.map { leaf -> TextBlock in
            let w = Double(leaf.w), h = Double(leaf.h)
            var o = pageOrientation
            if pageOrientation == .vertical {
                // 直排頁上只有一列高的橫條：書眉、頁碼、圖說
                if h < 1.5 * charSize, w > 1.15 * charSize { o = .horizontal }
            }
            return TextBlock(rect: leaf, orientation: o)
        }
        let layout = PageLayout(size: full, charSize: charSize, orientation: pageOrientation,
                                orientationIsCertain: certain, blocks: blocks, pictures: pictures,
                                inkRatio: Double(total) / Double(max(1, W * H)))
        // 橫排頁沒有私名號的問題，細直線（例如數字 1、丨）放回去
        if pageOrientation == .horizontal {
            map.paint(Set(thin.map(\.label)), value: 1, on: &ink)
        }
        return Prepared(layout: layout, ink: ink, clean: clean, thinLines: thin, map: map, threshold: threshold)
    }

    // MARK: - 方向

    /// 橫排：一行一行之間有整條空白；直排：一欄一欄之間有整條空白
    func orientation(of r: PixelRect, ink: InkMap, charSize: Double) -> TextOrientation? {
        guard Double(r.w) > 2.5 * charSize || Double(r.h) > 2.5 * charSize else { return nil }
        func blankRatio(_ profile: [Int], across: Int) -> Double {
            let eps = max(0, across / 400)
            var blank = 0
            for v in profile where v <= eps { blank += 1 }
            return Double(blank) / Double(max(1, profile.count))
        }
        let rows = blankRatio(ink.rowProfile(r), across: r.w)
        let cols = blankRatio(ink.columnProfile(r), across: r.h)
        // 單獨一行或一欄：看形狀
        if Double(r.h) < 1.6 * charSize, Double(r.w) > 3 * charSize { return .horizontal }
        if Double(r.w) < 1.6 * charSize, Double(r.h) > 3 * charSize { return .vertical }
        let d = rows - cols
        if d > 0.06 { return .horizontal }
        if d < -0.06 { return .vertical }
        return nil
    }

    // MARK: - 切區塊

    /// 沿著夠寬的空白遞迴切開，依閱讀順序輸出
    private func split(_ ink: InkMap, _ rect: PixelRect, charSize: Double, rightToLeft: Bool, depth: Int,
                       into out: inout [PixelRect]) {
        let r = ink.tighten(rect)
        // 太小的是雜點
        if r.isEmpty || (Double(max(r.w, r.h)) < 0.3 * charSize) { return }
        guard depth < 24 else { out.append(r); return }
        let rows = ink.rowProfile(r), cols = ink.columnProfile(r)
        let gapY = largestGap(rows, eps: r.w / 500), gapX = largestGap(cols, eps: r.h / 500)
        // 直排頁的欄距比較寬，橫切（上下分開書眉）比縱切優先
        let needY = 1.35 * charSize, needX = (rightToLeft ? 2.6 : 2.0) * charSize
        let ratioY = Double(gapY.length) / needY, ratioX = Double(gapX.length) / needX
        if ratioY >= 1, ratioY >= ratioX || rightToLeft {
            let cut = gapY.start + gapY.length / 2
            split(ink, PixelRect(x: r.x, y: r.y, w: r.w, h: cut), charSize: charSize, rightToLeft: rightToLeft, depth: depth + 1, into: &out)
            split(ink, PixelRect(x: r.x, y: r.y + cut, w: r.w, h: r.h - cut), charSize: charSize, rightToLeft: rightToLeft, depth: depth + 1, into: &out)
        } else if ratioX >= 1 {
            let cut = gapX.start + gapX.length / 2
            let left = PixelRect(x: r.x, y: r.y, w: cut, h: r.h)
            let right = PixelRect(x: r.x + cut, y: r.y, w: r.w - cut, h: r.h)
            for part in rightToLeft ? [right, left] : [left, right] {
                split(ink, part, charSize: charSize, rightToLeft: rightToLeft, depth: depth + 1, into: &out)
            }
        } else {
            out.append(r)
        }
    }

    private func largestGap(_ profile: [Int], eps: Int) -> (start: Int, length: Int) {
        var best = (start: 0, length: 0), start = -1
        for i in 0 ... profile.count {
            if i < profile.count, profile[i] <= eps {
                if start < 0 { start = i }
            } else if start >= 0 {
                // 靠邊的空白不算
                if start > 0, i < profile.count, i - start > best.length { best = (start, i - start) }
                start = -1
            }
        }
        return best
    }

    // MARK: - 圖片與黑邊

    private func pictureRegions(image: GrayImage, ink: InkMap, map: ComponentMap, charSize: Double) -> [PixelRect] {
        let W = image.width, H = image.height
        var found: [PixelRect] = []
        // 大而密的墨塊（線畫、實心圖）
        for c in map.components {
            let r = c.rect
            let density = Double(c.area) / Double(max(1, r.area))
            if Double(r.w) > 4 * charSize, Double(r.h) > 4 * charSize, density > 0.15,
               r.w > W / 9, r.h > H / 14 {
                found.append(r)
            }
        }
        // 網點或灰階照片：切成小格，墨多或灰階多的格子連成一大片
        let cell = max(8, Int(charSize * 0.75))
        let gw = W / cell, gh = H / cell
        if gw > 3, gh > 3 {
            var dense = [Bool](repeating: false, count: gw * gh)
            for gy in 0 ..< gh {
                for gx in 0 ..< gw {
                    var dark = 0, mid = 0
                    for y in stride(from: gy * cell, to: (gy + 1) * cell, by: 2) {
                        for x in stride(from: gx * cell, to: (gx + 1) * cell, by: 2) {
                            let v = image.pixels[y * W + x]
                            if ink.bits[y * W + x] != 0 { dark += 1 }
                            if v > 45, v < 205 { mid += 1 }
                        }
                    }
                    let n = ((cell + 1) / 2) * ((cell + 1) / 2)
                    dense[gy * gw + gx] = Double(dark) > 0.5 * Double(n) || Double(mid) > 0.6 * Double(n)
                }
            }
            // 連成一片的格子
            var seen = [Bool](repeating: false, count: gw * gh)
            for start in 0 ..< gw * gh where dense[start] && !seen[start] {
                var stack = [start], cells = 0
                var x0 = gw, x1 = 0, y0 = gh, y1 = 0
                seen[start] = true
                while let i = stack.popLast() {
                    cells += 1
                    let x = i % gw, y = i / gw
                    x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < gw, ny < gh else { continue }
                        let j = ny * gw + nx
                        if dense[j], !seen[j] { seen[j] = true; stack.append(j) }
                    }
                }
                let bw = x1 - x0 + 1, bh = y1 - y0 + 1
                if bw >= 6, bh >= 6, Double(cells) > 0.4 * Double(bw * bh) {
                    found.append(PixelRect(x: x0 * cell, y: y0 * cell, w: min(W, (x1 + 1) * cell) - x0 * cell,
                                           h: min(H, (y1 + 1) * cell) - y0 * cell))
                }
            }
        }
        // 重疊或緊鄰的合在一起
        var merged = true
        let near = Int(charSize)
        while merged {
            merged = false
            outer: for i in found.indices {
                for j in found.indices where j > i {
                    if !found[i].insetBy(-near).intersection(found[j]).isEmpty {
                        found[i] = found[i].union(found[j])
                        found.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
        }
        return found.map { $0.insetBy(-2).intersection(PixelRect(x: 0, y: 0, w: W, h: H)) }.sorted { $0.y < $1.y }
    }

    /// 掃描時留在四邊的黑條
    private func blackBorders(_ ink: InkMap) -> [PixelRect] {
        let full = PixelRect(x: 0, y: 0, w: ink.width, h: ink.height)
        let cols = ink.columnProfile(full), rows = ink.rowProfile(full)
        var out: [PixelRect] = []
        func run(_ p: [Int], across: Int, reversed: Bool) -> Int {
            let list = reversed ? Array(p.reversed()) : p
            var n = 0
            while n < list.count, Double(list[n]) > 0.7 * Double(across) { n += 1 }
            return n < list.count / 6 ? n : 0
        }
        let l = run(cols, across: ink.height, reversed: false), r = run(cols, across: ink.height, reversed: true)
        let t = run(rows, across: ink.width, reversed: false), b = run(rows, across: ink.width, reversed: true)
        if l > 0 { out.append(PixelRect(x: 0, y: 0, w: l + 1, h: ink.height)) }
        if r > 0 { out.append(PixelRect(x: ink.width - r - 1, y: 0, w: r + 1, h: ink.height)) }
        if t > 0 { out.append(PixelRect(x: 0, y: 0, w: ink.width, h: t + 1)) }
        if b > 0 { out.append(PixelRect(x: 0, y: ink.height - b - 1, w: ink.width, h: b + 1)) }
        return out
    }
}
