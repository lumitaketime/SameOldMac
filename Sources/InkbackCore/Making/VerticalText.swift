import Foundation

/// 一個字格。擠在一起的標點拆開之後，用 image 記下只屬於自己的墨
struct TextCell {
    var rect: PixelRect
    var image: GrayImage?
}

/// 直排的一欄
struct TextColumn {
    var rect: PixelRect
    /// 由上而下的字格
    var cells: [TextCell]
}

/// 直轉橫拼貼：把直排的每一欄切成單字，橫著排成一列，才能交給只認得橫排的文字辨識（SPEC M3）
struct VerticalText {
    let prepared: LayoutAnalyzer.Prepared
    private var image: GrayImage { prepared.clean }

    init(prepared: LayoutAnalyzer.Prepared) { self.prepared = prepared }

    // MARK: 切欄

    /// 一個直排區塊的各欄，由右到左
    func columns(in block: PixelRect) -> [TextColumn] {
        var ink = prepared.ink
        let cs = prepared.layout.charSize
        let profile = ink.columnProfile(block)
        // 先找出有墨的範圍
        var runs: [(Int, Int)] = []
        var start = -1
        for i in 0 ... profile.count {
            if i < profile.count, profile[i] > 0 {
                if start < 0 { start = i }
            } else if start >= 0 {
                runs.append((start, i))
                start = -1
            }
        }
        guard !runs.isEmpty else { return [] }
        // 只有一兩個字的欄會被左右部件切開：靠得很近、合起來不超過一個字寬就合併
        var merged: [(Int, Int)] = []
        for r in runs {
            if let last = merged.last, Double(r.0 - last.1) < 0.3 * cs, Double(r.1 - last.0) <= 1.25 * cs {
                merged[merged.count - 1].1 = r.1
            } else {
                merged.append(r)
            }
        }
        let widths = merged.map { Double($0.1 - $0.0) }.filter { $0 > 0.5 * cs }.sorted()
        let cw = widths.isEmpty ? cs : min(1.4 * cs, max(0.8 * cs, widths[widths.count / 2]))
        // 黏在一起的欄：在最少墨的地方切開
        var parts: [(Int, Int)] = []
        for r in merged {
            let n = Int((Double(r.1 - r.0) / (1.45 * cw)).rounded())
            guard n >= 2, Double(r.1 - r.0) > 1.7 * cw else { parts.append(r); continue }
            var from = r.0
            for k in 1 ..< n {
                let expect = Double(r.0) + Double(r.1 - r.0) * Double(k) / Double(n)
                let lo = max(from + 1, Int(expect - 0.4 * cw)), hi = min(r.1 - 1, Int(expect + 0.4 * cw))
                guard lo < hi else { continue }
                let cut = (lo ... hi).min { profile[$0] < profile[$1] } ?? Int(expect)
                parts.append((from, cut))
                from = cut
            }
            parts.append((from, r.1))
        }
        var columns: [PixelRect] = []
        for p in parts {
            let rect = ink.tighten(PixelRect(x: block.x + p.0, y: block.y, w: p.1 - p.0, h: block.h))
            // 太窄的是殘留的線條或雜點
            if rect.isEmpty { continue }
            if Double(rect.w) < 0.4 * cw, Double(rect.h) > 1.2 * cs || Double(rect.w) < 0.12 * cw { continue }
            columns.append(rect)
        }
        // 細直線放回去：在欄的中間（破折號、「丨」、字的豎筆）才放，靠左側的是私名號
        var restore = Set<Int32>()
        for t in prepared.thinLines {
            let mid = Double(t.rect.x) + Double(t.rect.w) / 2
            for c in columns where t.rect.y < c.maxY + Int(2 * cs) && t.rect.maxY > c.y - Int(2 * cs) {
                if mid > Double(c.x) + 0.04 * cw, mid < Double(c.maxX) + 0.12 * cw, Double(t.rect.h) < 5 * cs {
                    restore.insert(t.label)
                }
            }
        }
        prepared.map.paint(restore, value: 1, on: &ink)
        columns = columns.map { c in
            ink.tighten(PixelRect(x: c.x, y: block.y, w: min(c.w + Int(0.12 * cw), image.width - c.x), h: block.h))
        }.filter { !$0.isEmpty }
        columns.sort { $0.x > $1.x }
        let pitch = charPitch(columns, ink: ink, width: cw)
        // 墨比一個頓號還少的格子是污點
        let speck = max(4, Int(0.012 * pitch * pitch))
        func isSpeck(_ r: PixelRect) -> Bool { ink.rowProfile(r).reduce(0, +) <= speck }
        // 同一欄中間空了很多字：是兩樣東西（例如側邊的書眉和頁碼）
        columns = columns.flatMap { splitAtWideGaps($0, ink: ink, gap: Int(5 * pitch), noise: speck) }
        return columns.compactMap { c in
            // 大標題那一欄的字比較大，字距跟著放大
            let big = Double(c.w) > 1.3 * cw
            let w = Double(c.w)
            let p = !big ? pitch : (Double(c.h) > 10 * w ? charPitch([c], ink: ink, width: w) : 1.06 * w)
            let parts = cells(in: c, ink: ink, pitch: p).filter { !isSpeck($0) }
            guard !parts.isEmpty else { return nil }
            return TextColumn(rect: parts.count == 1 ? ink.tighten(parts[0]) : c,
                              cells: parts.flatMap { splitPunctuation($0, ink: ink, pitch: p) })
        }
    }

    private func splitAtWideGaps(_ c: PixelRect, ink: InkMap, gap: Int, noise: Int) -> [PixelRect] {
        let q = ink.rowProfile(c)
        var parts: [(Int, Int)] = [], start = -1, last = -1
        for i in q.indices where q[i] > 0 {
            if start < 0 { start = i } else if i - last > gap { parts.append((start, last + 1)); start = i }
            last = i
        }
        if start >= 0 { parts.append((start, last + 1)) }
        guard parts.count > 1 else { return [c] }
        return parts.map { ink.tighten(PixelRect(x: c.x, y: c.y + $0.0, w: c.w, h: $0.1 - $0.0)) }
            .filter { !$0.isEmpty && ink.rowProfile($0).reduce(0, +) > noise }
    }

    /// 上下兩個字的距離：各欄墨量曲線的自相關
    private func charPitch(_ columns: [PixelRect], ink: InkMap, width cw: Double) -> Double {
        let lo = max(4, Int(0.85 * cw)), hi = Int(1.6 * cw)
        guard hi > lo else { return cw }
        var score = [Double](repeating: 0, count: hi - lo + 1)
        for c in columns where Double(c.h) > 4 * cw {
            let p = ink.rowProfile(c).map(Double.init)
            let mean = p.reduce(0, +) / Double(p.count)
            let q = p.map { $0 - mean }
            for lag in lo ... hi {
                guard q.count > lag + 4 else { continue }
                var s = 0.0
                for i in 0 ..< q.count - lag { s += q[i] * q[i + lag] }
                score[lag - lo] += s / Double(q.count - lag) * Double(q.count)
            }
        }
        guard let best = score.indices.max(by: { score[$0] < score[$1] }), score[best] > 0 else { return 1.05 * cw }
        return Double(lo + best)
    }

    // MARK: 切字

    /// 用動態規劃找切點：每格的高度盡量接近字距，切線盡量落在空白處
    private func cells(in column: PixelRect, ink: InkMap, pitch p: Double) -> [PixelRect] {
        let profile = ink.rowProfile(column)
        let H = profile.count
        guard H > 0 else { return [] }
        if Double(H) < 1.3 * p { return [column] }
        // 每個位置往下第一個有墨的列、往上最後一個有墨的列
        var nextInk = [Int](repeating: H, count: H + 1), lastInk = [Int](repeating: -1, count: H + 1)
        for y in stride(from: H - 1, through: 0, by: -1) { nextInk[y] = profile[y] > 0 ? y : nextInk[y + 1] }
        for y in 1 ... H { lastInk[y] = profile[y - 1] > 0 ? y - 1 : lastInk[y - 1] }
        let minLen = max(2, Int(0.3 * p)), maxLen = max(minLen + 1, Int(1.45 * p))
        let W = Double(max(1, column.w))
        var cost = [Double](repeating: .infinity, count: H + 1), from = [Int](repeating: -1, count: H + 1)
        cost[0] = 0
        for y in 1 ... H {
            let cutInk = y < H ? Double(min(profile[y - 1], profile[y])) / W : 0
            // 字和字之間的空隙通常比字裡面的（例如「論」「言」的筆畫之間）寬
            let gap = Double(max(0, nextInk[y] - lastInk[y] - 1))
            let cut = y < H ? 10 * cutInk + 0.25 * max(0, 1 - gap / (0.12 * p)) : 0
            let lowest = max(0, y - maxLen)
            // 靠近開頭和結尾的一格可以比較短
            var s = y - (y == H ? 1 : minLen)
            while s >= lowest {
                defer { s -= 1 }
                guard cost[s] < .infinity else { continue }
                let a = nextInk[s], b = lastInk[y]
                let seg: Double
                if a >= y || b < s {
                    seg = 0.02
                } else {
                    let d = (Double(y - s) - p) / p
                    let full = 4 * d * d
                    let inkHeight = Double(b - a + 1)
                    // 標點只佔半格，短一點沒關係
                    // 欄的外框只包住墨：第一格的上引號、最後一格的句號本來就會短
                    let small = s == 0 || y == H ? 0.08 : 0.2 + 0.2 * abs(d)
                    seg = inkHeight < 0.5 * p && d < 0 ? min(full, small) : full
                }
                let total = cost[s] + seg + cut
                if total < cost[y] { cost[y] = total; from[y] = s }
            }
        }
        var cuts = [H], y = H
        while y > 0, from[y] >= 0 { y = from[y]; cuts.append(y) }
        cuts.reverse()
        var out: [PixelRect] = []
        for i in 0 ..< cuts.count - 1 {
            let a = cuts[i], b = cuts[i + 1]
            guard nextInk[a] < b else { continue }
            out.append(PixelRect(x: column.x, y: column.y + a, w: column.w, h: b - a))
        }
        return out
    }

    enum Corner { case open, close }

    /// 是不是直排引號的形狀：﹁（上、右是實的）或 ﹂（下、左是實的）
    private func corner(_ box: PixelRect, ink: InkMap, pitch p: Double) -> Corner? {
        let w = Double(box.w) / p, h = Double(box.h) / p
        guard w < 0.82, h < 0.66, min(w, h) > 0.14, max(w, h) > 0.2 else { return nil }
        let rows = ink.rowProfile(box)
        guard Double(rows.reduce(0, +)) / Double(max(1, box.area)) < 0.66 else { return nil }
        func filled(_ r: PixelRect, alongX: Bool) -> Double {
            let q = alongX ? ink.columnProfile(r) : ink.rowProfile(r)
            return Double(q.filter { $0 > 0 }.count) / Double(max(1, q.count))
        }
        let t = max(2, min(box.w, box.h) / 4)
        let top = filled(PixelRect(x: box.x, y: box.y, w: box.w, h: t), alongX: true)
        let bottom = filled(PixelRect(x: box.x, y: box.maxY - t, w: box.w, h: t), alongX: true)
        let left = filled(PixelRect(x: box.x, y: box.y, w: t, h: box.h), alongX: false)
        let right = filled(PixelRect(x: box.maxX - t, y: box.y, w: t, h: box.h), alongX: false)
        if top > 0.85, right > 0.85, left < 0.7, bottom < 0.7 { return .open }
        if bottom > 0.85, left > 0.85, right < 0.7, top < 0.7 { return .close }
        return nil
    }

    /// 是不是直排的括號、書名號（︵︶︿﹀︽︾）：扁扁的、左右對稱，中間比兩邊高（或低）
    private func isArc(_ box: PixelRect, ink: InkMap, pitch p: Double) -> Bool {
        let w = Double(box.w) / p, h = Double(box.h) / p
        guard w > 0.5, h > 0.12, h < 0.52, box.w >= 8 else { return false }
        // 某幾欄裡，第一個和最後一個有墨的列
        func span(_ from: Double, _ to: Double) -> (Double, Double)? {
            let r = PixelRect(x: box.x + Int(from * Double(box.w)), y: box.y, w: max(1, Int((to - from) * Double(box.w))), h: box.h)
            let q = ink.rowProfile(r)
            guard let a = q.firstIndex(where: { $0 > 0 }), let b = q.lastIndex(where: { $0 > 0 }) else { return nil }
            return (Double(a) / Double(box.h), Double(b + 1) / Double(box.h))
        }
        guard let l = span(0, 0.12), let m = span(0.42, 0.58), let r = span(0.88, 1) else { return false }
        let up = m.0 < 0.15 && l.0 - m.0 > 0.25 && r.0 - m.0 > 0.25 && l.1 > 0.85 && r.1 > 0.85 && m.1 < 0.9
        let down = m.1 > 0.85 && m.1 - l.1 > 0.25 && m.1 - r.1 > 0.25 && l.0 < 0.15 && r.0 < 0.15 && m.0 > 0.1
        return up || down
    }

    /// 「。﹂」「：﹁」常擠在同一格：引號自己拆成一格
    private func splitPunctuation(_ cell: PixelRect, ink: InkMap, pitch p: Double) -> [TextCell] {
        if let pair = splitOverlapping(cell, pitch: p) { return pair }
        return splitByGap(cell, ink: ink, pitch: p).map { TextCell(rect: $0) }
    }

    /// 引號的短邊和「！」「。」高低重疊，切不開：用連通元件分開
    private func splitOverlapping(_ cell: PixelRect, pitch p: Double) -> [TextCell]? {
        let grown = PixelRect(x: cell.x - 1, y: cell.y, w: cell.w + 2, h: cell.h).intersection(image.bounds)
        let g = image.crop(grown)
        let ink = InkMap(g, threshold: prepared.threshold)
        let map = ComponentMap(ink)
        guard map.components.count >= 2, map.components.count <= 5 else { return nil }
        for c in map.components {
            guard let kind = corner(c.rect, ink: ink, pitch: p) else { continue }
            let others = map.components.filter { $0.label != c.label && $0.area > 2 }
            let rest = others.reduce(PixelRect(x: 0, y: 0, w: 0, h: 0)) { $0.union($1.rect) }
            guard !rest.isEmpty, Double(rest.w) < 0.5 * p, Double(rest.h) < 0.8 * p else { continue }
            var quote = g, mark = g
            map.whiten(Set(map.components.map(\.label)).subtracting([c.label]), on: &quote)
            map.whiten([c.label], on: &mark)
            let q = TextCell(rect: cell, image: quote), m = TextCell(rect: cell, image: mark)
            return kind == .close ? [m, q] : [q, m]
        }
        return nil
    }

    private func splitByGap(_ cell: PixelRect, ink: InkMap, pitch p: Double) -> [PixelRect] {
        let rows = ink.rowProfile(cell)
        var parts: [(Int, Int)] = [], start = -1
        for i in 0 ... rows.count {
            if i < rows.count, rows[i] > 0 {
                if start < 0 { start = i }
            } else if start >= 0 {
                parts.append((start, i))
                start = -1
            }
        }
        guard parts.count >= 2 else { return [cell] }
        func rect(_ a: Int, _ b: Int) -> PixelRect { PixelRect(x: cell.x, y: cell.y + a, w: cell.w, h: b - a) }
        let last = parts[parts.count - 1], first = parts[0]
        // 「﹀，」：括號後面緊跟著小標點（後面如果是寬的筆畫，就是「合」「令」這種字，不能拆）
        let rest = ink.tighten(rect(parts[1].0, last.1))
        if Double(rest.w) < 0.35 * p, Double(rest.h) < 0.6 * p, isArc(ink.tighten(rect(first.0, first.1)), ink: ink, pitch: p) {
            let cut = (first.1 + parts[1].0) / 2
            return [rect(0, cut), rect(cut, cell.h)]
        }
        if corner(ink.tighten(rect(last.0, last.1)), ink: ink, pitch: p) != nil {
            let cut = (parts[parts.count - 2].1 + last.0) / 2
            return splitByGap(rect(0, cut), ink: ink, pitch: p) + [rect(cut, cell.h)]
        }
        if corner(ink.tighten(rect(first.0, first.1)), ink: ink, pitch: p) != nil {
            let cut = (first.1 + parts[1].0) / 2
            return [rect(0, cut)] + splitByGap(rect(cut, cell.h), ink: ink, pitch: p)
        }
        return [cell]
    }

    // MARK: 拼貼

    /// 拼好的圖，和每一列對應到原來的哪一欄
    struct Strip {
        var image: GrayImage
        var rows: [(range: Range<Int>, line: Int)]
        var charSize: Double
    }

    enum Line {
        case column(TextColumn)
        /// 直排頁上的橫排小塊（書眉、頁碼、圖說），照原樣貼上
        case row(PixelRect)

        var rect: PixelRect {
            switch self {
            case .column(let c): return c.rect
            case .row(let r): return r
            }
        }
    }

    /// 把好幾欄拼成一張橫排的圖
    func compose(_ lines: [Line], target: Double = 46) -> Strip {
        let cs = prepared.layout.charSize
        let scale = min(4, max(1, target / cs))
        var pieces: [(GrayImage, Int)] = []
        for (i, line) in lines.enumerated() {
            switch line {
            case .column(let c):
                let slot = Int((Double(max(c.rect.w, Int(cs))) * 1.06).rounded(.up)) + 2
                var strip = GrayImage(width: slot * max(1, c.cells.count), height: slot + 4)
                for (k, cell) in c.cells.enumerated() {
                    let g = glyph(cell, column: c.rect, slot: slot)
                    strip.paste(g, x: k * slot + (slot - g.width) / 2, y: 2 + (slot - g.height) / 2)
                }
                pieces.append((strip, i))
            case .row(let r):
                pieces.append((image.crop(r.insetBy(-2)), i))
            }
        }
        let gap = Int(0.9 * cs), margin = Int(1.2 * cs)
        let width = (pieces.map { $0.0.width }.max() ?? 1) + 2 * margin
        let height = pieces.reduce(2 * margin) { $0 + $1.0.height + gap }
        var canvas = GrayImage(width: width, height: height)
        var y = margin
        var rows: [(range: Range<Int>, line: Int)] = []
        for (piece, i) in pieces {
            canvas.paste(piece, x: margin, y: y)
            let a = Int(Double(y - gap / 2) * scale), b = Int(Double(y + piece.height + gap / 2) * scale)
            rows.append((a ..< b, i))
            y += piece.height + gap
        }
        return Strip(image: canvas.scaled(by: scale), rows: rows, charSize: cs * scale)
    }

    /// 取出一個字；直排專用的標點轉成橫排的樣子
    private func glyph(_ part: TextCell, column: PixelRect, slot: Int) -> GrayImage {
        let cell = part.rect
        // 用移除過私名號的二值圖當遮罩，只留下這一格自己的墨
        let grown = PixelRect(x: cell.x - 1, y: cell.y, w: cell.w + 2, h: cell.h).intersection(image.bounds)
        var g = part.image ?? image.crop(grown)
        for t in prepared.thinLines where Double(t.rect.x) + Double(t.rect.w) / 2 <= Double(column.x) + 0.04 * Double(column.w) {
            let r = t.rect.insetBy(-1).intersection(grown)
            guard !r.isEmpty else { continue }
            for y in r.y ..< r.maxY {
                for x in r.x ..< r.maxX { g.pixels[(y - grown.y) * grown.w + (x - grown.x)] = 255 }
            }
        }
        let ink = InkMap(g, threshold: prepared.threshold)
        let box = ink.tighten(g.bounds)
        guard !box.isEmpty else { return g }
        let s = Double(slot)
        let w = Double(box.w) / s, h = Double(box.h) / s
        let body = g.crop(box.insetBy(-1))

        func place(_ piece: GrayImage, x: Double, y: Double) -> GrayImage {
            var out = GrayImage(width: slot, height: slot)
            out.paste(piece, x: Int(x * s - Double(piece.width) / 2), y: Int(y * s - Double(piece.height) / 2))
            return out
        }
        // 墨在直方向、橫方向各分成幾段
        func runs(_ q: [Int]) -> [Int] {
            var out: [Int] = [], n = 0
            for v in q + [0] { if v > 0 { n += 1 } else if n > 0 { out.append(n); n = 0 } }
            return out
        }
        let down = runs(ink.rowProfile(box)), across = runs(ink.columnProfile(box))
        // 直的破折號（一整條）、刪節號（三個以上大小差不多的點）
        if w < 0.24, h > 0.6, down.count == 1 || (down.count >= 3 && (down.max() ?? 0) <= 2 * (down.min() ?? 1) + 1) {
            return place(body.rotatedCCW(), x: 0.5, y: 0.5)
        }
        // 有些書直排的冒號是左右兩點
        if h < 0.24, w > 0.32, w < 0.75, across.count == 2, abs(across[0] - across[1]) <= 2 {
            return place(body.rotatedCCW(), x: 0.5, y: 0.5)
        }
        if isArc(box, ink: ink, pitch: s) { return place(body.rotatedCCW(), x: 0.5, y: 0.5) }
        switch corner(box, ink: ink, pitch: s) {
        case .open?: return place(body.rotatedCCW(), x: 0.72, y: 0.36)     // ﹁ → 「
        case .close?: return place(body.rotatedCCW(), x: 0.28, y: 0.64)    // ﹂ → 」
        case nil: break
        }
        // 逗號、句號、頓號：直排時偏右上，移到橫排的左下
        if w < 0.45, h < 0.45 { return place(body, x: 0.24, y: 0.78) }
        // 其他就是一般的字，保留在格子裡的位置
        let y0 = (slot - g.height) / 2
        var out = GrayImage(width: max(slot, g.width), height: max(slot, g.height))
        out.paste(g, x: (out.width - g.width) / 2, y: max(0, y0))
        return out
    }
}
