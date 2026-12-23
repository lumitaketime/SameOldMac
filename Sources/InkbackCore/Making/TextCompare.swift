import Foundation
#if canImport(CoreText)
import CoreText
import CoreGraphics
#endif

/// 比對兩份文字哪裡不同
enum TextCompare {
    struct Difference: Equatable {
        var a: Range<Int>
        var b: Range<Int>
    }

    /// 比對時視為相同的寫法：全形與半形、康熙部首、直排專用標點
    static func key(_ c: Character) -> Character {
        guard let u = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return c }
        if (0x2E80 ... 0x2FDF).contains(u.value) { return TextCleaner.radicals(String(c)).first ?? c }
        var k = TextCleaner.punctuation[c] ?? c
        if let v = k.unicodeScalars.first?.value, (0xFF01 ... 0xFF5E).contains(v), let s = Unicode.Scalar(v - 0xFEE0) { k = Character(s) }
        switch k {
        case ".": return "。"
        case "・", "‧", "•": return "·"
        case "“", "”", "\"": return "\""
        default: return k
        }
    }

    /// 最少的增、刪、改；相連的合成一段。不同的地方以 a、b 的索引表示。
    static func differences(_ a: [Character], _ b: [Character]) -> [Difference] {
        let x = a.map(key), y = b.map(key)
        let n = x.count, m = y.count
        var d = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 0 ... n { d[i][0] = i }
        for j in 0 ... m { d[0][j] = j }
        if n > 0, m > 0 {
            for i in 1 ... n {
                for j in 1 ... m { d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            }
        }
        var out: [Difference] = []
        func add(_ i: Int, _ j: Int, _ i1: Int, _ j1: Int) {
            if let l = out.last, l.a.lowerBound == i1, l.b.lowerBound == j1 {
                out[out.count - 1] = Difference(a: i ..< l.a.upperBound, b: j ..< l.b.upperBound)
            } else {
                out.append(Difference(a: i ..< i1, b: j ..< j1))
            }
        }
        var i = n, j = m
        while i > 0 || j > 0 {
            if i > 0, j > 0, x[i - 1] == y[j - 1], d[i][j] == d[i - 1][j - 1] { i -= 1; j -= 1; continue }
            if i > 0, j > 0, d[i][j] == d[i - 1][j - 1] + 1 { add(i - 1, j - 1, i, j); i -= 1; j -= 1 }
            else if i > 0, d[i][j] == d[i - 1][j] + 1 { add(i - 1, j, i, j); i -= 1 }
            else { add(i, j - 1, i, j); j -= 1 }
        }
        return out.reversed()
    }

    /// 0（完全不同）～1（相同），不看空白與全半形
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = a.filter { !$0.isWhitespace }.map(key), y = b.filter { !$0.isWhitespace }.map(key)
        let n = max(x.count, y.count)
        return n == 0 ? 1 : 1 - Double(EditDistance.distance(x, y)) / Double(n)
    }

    /// 只差在簡繁、異體或全半形
    static func isVariant(_ a: String, _ b: String) -> Bool {
        guard a != b else { return true }
        func plain(_ s: String) -> String {
            let k = String(s.map(key))
            return (k.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? k).precomposedStringWithCompatibilityMapping
        }
        return plain(a) == plain(b)
    }
}

/// 兩個字的字形有多像（0～1）：用系統字型畫成小圖、稍微模糊之後算相關係數
public enum GlyphSimilarity {
    /// 夠像、可以自動套用的門檻。用 49 組形近字試過：48 組過關，隨便兩個常用字只有不到 4% 會過
    public static let threshold = 0.65

    /// 沒有字型可用（不是 Mac）時回傳 nil
    public static func score(_ a: Character, _ b: Character) -> Double? {
        #if canImport(CoreText)
        guard let x = bitmap(a), let y = bitmap(b) else { return nil }
        return correlation(x, y)
        #else
        return nil
        #endif
    }

    static func correlation(_ x: [Double], _ y: [Double]) -> Double {
        let n = Double(x.count), mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        var xy = 0.0, xx = 0.0, yy = 0.0
        for i in x.indices {
            let p = x[i] - mx, q = y[i] - my
            xy += p * q; xx += p * p; yy += q * q
        }
        return xx > 0 && yy > 0 ? max(0, xy / (xx * yy).squareRoot()) : 0
    }

    #if canImport(CoreText)
    private static let lock = NSLock()
    private static var cache: [Character: [Double]] = [:]

    private static func bitmap(_ c: Character) -> [Double]? {
        lock.lock(); defer { lock.unlock() }
        if let b = cache[c] { return b }
        let side = 32
        guard let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        g.setFillColor(gray: 0, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let font = CTFontCreateWithName("PingFangTC-Regular" as CFString, 28, nil)
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                         NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]
        g.textPosition = CGPoint(x: 2, y: 5)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: String(c), attributes: attributes)), g)
        guard let data = g.data else { return nil }
        let raw = data.bindMemory(to: UInt8.self, capacity: side * side)
        var p = (0 ..< side * side).map { Double(raw[$0]) }
        p = blurred(p, side)
        cache[c] = p
        return p
    }
    #endif

    static func blurred(_ p: [Double], _ side: Int) -> [Double] {
        var out = p
        for y in 0 ..< side {
            for x in 0 ..< side {
                var sum = 0.0, n = 0.0
                for yy in max(0, y - 1) ... min(side - 1, y + 1) {
                    for xx in max(0, x - 1) ... min(side - 1, x + 1) { sum += p[yy * side + xx]; n += 1 }
                }
                out[y * side + x] = sum / n
            }
        }
        return out
    }
}
