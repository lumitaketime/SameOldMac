import Foundation

/// 像素座標的矩形（原點在左上）
public struct PixelRect: Equatable, Sendable {
    public var x: Int, y: Int, w: Int, h: Int
    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }
    public var maxX: Int { x + w }
    public var maxY: Int { y + h }
    public var area: Int { w * h }
    public var isEmpty: Bool { w <= 0 || h <= 0 }

    public func union(_ o: PixelRect) -> PixelRect {
        if isEmpty { return o }
        if o.isEmpty { return self }
        let x0 = min(x, o.x), y0 = min(y, o.y)
        return PixelRect(x: x0, y: y0, w: max(maxX, o.maxX) - x0, h: max(maxY, o.maxY) - y0)
    }

    public func intersection(_ o: PixelRect) -> PixelRect {
        let x0 = max(x, o.x), y0 = max(y, o.y)
        return PixelRect(x: x0, y: y0, w: max(0, min(maxX, o.maxX) - x0), h: max(0, min(maxY, o.maxY) - y0))
    }

    public func insetBy(_ d: Int) -> PixelRect { PixelRect(x: x + d, y: y + d, w: w - 2 * d, h: h - 2 * d) }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= Double(x) && px < Double(maxX) && py >= Double(y) && py < Double(maxY)
    }
}

/// 8 位元灰階圖：0 是黑、255 是白
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, fill: UInt8 = 255) {
        self.width = max(0, width)
        self.height = max(0, height)
        pixels = [UInt8](repeating: fill, count: self.width * self.height)
    }

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public var bounds: PixelRect { PixelRect(x: 0, y: 0, w: width, h: height) }

    public func inverted() -> GrayImage {
        GrayImage(width: width, height: height, pixels: pixels.map { 255 - $0 })
    }

    public var histogram: [Int] {
        var h = [Int](repeating: 0, count: 256)
        for p in pixels { h[Int(p)] += 1 }
        return h
    }

    /// 分開紙和墨的灰階門檻（Otsu），限制在合理範圍內
    public static func threshold(_ h: [Int]) -> UInt8 {
        let total = h.reduce(0, +)
        guard total > 0 else { return 128 }
        var sum = 0.0
        for i in 0 ..< 256 { sum += Double(i) * Double(h[i]) }
        var sumB = 0.0, wB = 0.0, best = -1.0, t = 128
        for i in 0 ..< 256 {
            wB += Double(h[i])
            if wB == 0 { continue }
            let wF = Double(total) - wB
            if wF == 0 { break }
            sumB += Double(i) * Double(h[i])
            let d = sumB / wB - (sum - sumB) / wF
            let between = wB * wF * d * d
            if between > best { best = between; t = i }
        }
        return UInt8(min(190, max(80, t)))
    }

    public func crop(_ r: PixelRect) -> GrayImage {
        let c = r.intersection(bounds)
        var out = GrayImage(width: c.w, height: c.h)
        guard !c.isEmpty else { return out }
        for y in 0 ..< c.h {
            let s = (c.y + y) * width + c.x
            out.pixels.replaceSubrange(y * c.w ..< (y + 1) * c.w, with: pixels[s ..< s + c.w])
        }
        return out
    }

    /// 貼上另一張圖；取較深的顏色，重疊時不會互相蓋掉
    public mutating func paste(_ src: GrayImage, x: Int, y: Int) {
        for sy in 0 ..< src.height {
            let dy = y + sy
            if dy < 0 || dy >= height { continue }
            for sx in 0 ..< src.width {
                let dx = x + sx
                if dx < 0 || dx >= width { continue }
                let i = dy * width + dx
                pixels[i] = min(pixels[i], src.pixels[sy * src.width + sx])
            }
        }
    }

    /// 逆時針轉 90 度
    public func rotatedCCW() -> GrayImage {
        var out = GrayImage(width: height, height: width)
        for y in 0 ..< height {
            for x in 0 ..< width {
                out.pixels[(width - 1 - x) * height + y] = pixels[y * width + x]
            }
        }
        return out
    }

    /// 雙線性放大（或小幅縮小）
    public func scaled(by f: Double) -> GrayImage {
        if abs(f - 1) < 0.001 || width == 0 || height == 0 { return self }
        let w = max(1, Int((Double(width) * f).rounded())), h = max(1, Int((Double(height) * f).rounded()))
        var out = GrayImage(width: w, height: h)
        // 每一欄的取樣位置先算好
        var x0s = [Int](repeating: 0, count: w), x1s = x0s, fx = [Int](repeating: 0, count: w)
        for x in 0 ..< w {
            let s = min(Double(width - 1), max(0, (Double(x) + 0.5) / f - 0.5))
            x0s[x] = Int(s)
            x1s[x] = min(width - 1, x0s[x] + 1)
            fx[x] = Int((s - Double(x0s[x])) * 256)
        }
        pixels.withUnsafeBufferPointer { src in
            out.pixels.withUnsafeMutableBufferPointer { dst in
                for y in 0 ..< h {
                    let s = min(Double(height - 1), max(0, (Double(y) + 0.5) / f - 0.5))
                    let y0 = Int(s), y1 = min(height - 1, y0 + 1), fy = Int((s - Double(y0)) * 256)
                    let a = y0 * width, b = y1 * width
                    for x in 0 ..< w {
                        let i = x0s[x], j = x1s[x], u = fx[x]
                        let top = Int(src[a + i]) * (256 - u) + Int(src[a + j]) * u
                        let bottom = Int(src[b + i]) * (256 - u) + Int(src[b + j]) * u
                        dst[y * w + x] = UInt8(clamping: (top * (256 - fy) + bottom * fy) >> 16)
                    }
                }
            }
        }
        return out
    }
}

/// 二值圖：1 是墨、0 是紙
struct InkMap {
    let width: Int
    let height: Int
    var bits: [UInt8]

    init(_ image: GrayImage, threshold: UInt8) {
        width = image.width
        height = image.height
        bits = image.pixels.map { $0 < threshold ? 1 : 0 }
    }

    /// 每一列（y）在矩形範圍內的墨點數
    func rowProfile(_ r: PixelRect) -> [Int] {
        var out = [Int](repeating: 0, count: max(0, r.h))
        bits.withUnsafeBufferPointer { b in
            for y in 0 ..< max(0, r.h) {
                var n = 0
                let base = (r.y + y) * width + r.x
                for x in 0 ..< r.w { n += Int(b[base + x]) }
                out[y] = n
            }
        }
        return out
    }

    /// 每一欄（x）在矩形範圍內的墨點數
    func columnProfile(_ r: PixelRect) -> [Int] {
        var out = [Int](repeating: 0, count: max(0, r.w))
        bits.withUnsafeBufferPointer { b in
            for y in 0 ..< max(0, r.h) {
                let base = (r.y + y) * width + r.x
                for x in 0 ..< r.w { out[x] += Int(b[base + x]) }
            }
        }
        return out
    }

    mutating func clear(_ r: PixelRect) {
        let c = r.intersection(PixelRect(x: 0, y: 0, w: width, h: height))
        guard !c.isEmpty else { return }
        for y in c.y ..< c.maxY {
            for x in c.x ..< c.maxX { bits[y * width + x] = 0 }
        }
    }

    /// 縮到剛好包住墨點
    func tighten(_ r: PixelRect) -> PixelRect {
        let rows = rowProfile(r)
        guard let y0 = rows.firstIndex(where: { $0 > 0 }), let y1 = rows.lastIndex(where: { $0 > 0 }) else {
            return PixelRect(x: r.x, y: r.y, w: 0, h: 0)
        }
        let inner = PixelRect(x: r.x, y: r.y + y0, w: r.w, h: y1 - y0 + 1)
        let cols = columnProfile(inner)
        let x0 = cols.firstIndex { $0 > 0 } ?? 0, x1 = cols.lastIndex { $0 > 0 } ?? 0
        return PixelRect(x: r.x + x0, y: inner.y, w: x1 - x0 + 1, h: inner.h)
    }
}

/// 連在一起的一塊墨
struct InkComponent {
    var label: Int32
    var rect: PixelRect
    var area: Int
}

/// 連通元件（八方向相連），用逐列的線段合併
struct ComponentMap {
    private struct Run { var y: Int; var x0: Int; var x1: Int; var parent: Int }
    private(set) var components: [InkComponent] = []
    private var runs: [Run] = []

    init(_ ink: InkMap) {
        var runs: [Run] = []
        var parent: [Int] = []
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var prevStart = 0, prevEnd = 0
        ink.bits.withUnsafeBufferPointer { b in
            for y in 0 ..< ink.height {
                let start = runs.count
                let base = y * ink.width
                var x = 0
                var p = prevStart
                while x < ink.width {
                    if b[base + x] == 0 { x += 1; continue }
                    let x0 = x
                    while x < ink.width, b[base + x] != 0 { x += 1 }
                    let id = runs.count
                    runs.append(Run(y: y, x0: x0, x1: x - 1, parent: 0))
                    parent.append(id)
                    while p < prevEnd, runs[p].x1 < x0 - 1 { p += 1 }
                    var q = p
                    while q < prevEnd, runs[q].x0 <= x {
                        let a = find(q), c = find(id)
                        if a != c { parent[max(a, c)] = min(a, c) }
                        q += 1
                    }
                }
                prevStart = start
                prevEnd = runs.count
            }
        }
        var index: [Int: Int] = [:]
        for i in runs.indices {
            let root = find(i)
            runs[i].parent = root
            let r = runs[i]
            let rect = PixelRect(x: r.x0, y: r.y, w: r.x1 - r.x0 + 1, h: 1)
            if let k = index[root] {
                components[k].rect = components[k].rect.union(rect)
                components[k].area += rect.w
            } else {
                index[root] = components.count
                components.append(InkComponent(label: Int32(root), rect: rect, area: rect.w))
            }
        }
        self.runs = runs
    }

    /// 在灰階圖上把某些元件塗白（連同邊緣一個像素）
    func whiten(_ labels: Set<Int32>, on image: inout GrayImage) {
        guard !labels.isEmpty else { return }
        for r in runs where labels.contains(Int32(r.parent)) {
            for x in max(0, r.x0 - 1) ... min(image.width - 1, r.x1 + 1) { image.pixels[r.y * image.width + x] = 255 }
        }
    }

    /// 從二值圖擦掉或補回某些元件
    func paint(_ labels: Set<Int32>, value: UInt8, on ink: inout InkMap) {
        guard !labels.isEmpty else { return }
        for r in runs where labels.contains(Int32(r.parent)) {
            for x in r.x0 ... r.x1 { ink.bits[r.y * ink.width + x] = value }
        }
    }
}
