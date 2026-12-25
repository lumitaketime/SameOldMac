import AppKit
import InkbackCore

/// 一頁一張圖的書（PDF、設定裡的示範書）：把書頁畫成剛好大小的圖
public protocol PageImageSource: AnyObject, Sendable {
    var pageCount: Int { get }
    /// 書頁的寬高比（寬／高）
    var aspect: Double { get }
    /// 把第幾頁（從 0 開始）畫進 ctx：原點在左下，範圍是整個 width × height。會在背景執行緒呼叫。
    func draw(page: Int, in ctx: CGContext, width: CGFloat, height: CGFloat)
}

/// 書頁圖要怎麼上色
struct PageImageStyle: Hashable, Sendable {
    /// 書脊在書頁的哪一邊；單頁時沒有
    enum Spine: Hashable, Sendable { case none, left, right }
    var theme: ReaderTheme
    var inverts: Bool
    var spine: Spine
}

enum PagePainter {
    /// 畫好一頁：內容、背景色、書脊的陰影、紙邊
    static func image(_ source: PageImageSource, page: Int, width: Int, height: Int, style: PageImageStyle) -> CGImage? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        func fill(_ c: ReaderRGB, _ mode: CGBlendMode, alpha: CGFloat = 1) {
            ctx.setBlendMode(mode)
            ctx.setFillColor(CGColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: alpha))
            ctx.fill(all)
            ctx.setBlendMode(.normal)
        }
        let white = ReaderRGB(hex: 0xFFFFFF)
        fill(white, .normal)
        ctx.interpolationQuality = .high
        ctx.saveGState()
        source.draw(page: page, in: ctx, width: CGFloat(width), height: CGFloat(height))
        ctx.restoreGState()

        switch style.theme {
        case .white: break
        case .sepia: fill(style.theme.paper, .multiply)
        case .gray, .night:
            if style.inverts {
                // 黑白反轉，再把白字調成內文的顏色、黑底調成紙的顏色
                fill(white, .difference)
                fill(style.theme.ink, .multiply)
                fill(style.theme.paper, .screen)
            } else {
                fill(ReaderRGB(hex: style.theme == .night ? 0xB8B8B8 : 0xD8D8D8), .multiply)
            }
        }

        // 靠書脊的地方稍微暗一點，看起來像翻開的書
        if style.spine != .none {
            let dark = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: style.theme.isDark ? 0.4 : 0.2)
            let soft = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: style.theme.isDark ? 0.12 : 0.05)
            let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
            if let g = CGGradient(colorsSpace: space, colors: [dark, soft, clear] as CFArray, locations: [0, 0.3, 1]) {
                let w = CGFloat(width) * 0.07, left = style.spine == .left
                ctx.drawLinearGradient(g, start: CGPoint(x: left ? 0 : CGFloat(width), y: 0),
                                       end: CGPoint(x: left ? w : CGFloat(width) - w, y: 0), options: [])
            }
        }
        // 紙邊一條細線：紙和桌面顏色接近時也分得出來
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: style.theme.isDark ? 0.5 : 0.14))
        ctx.setLineWidth(2)
        ctx.move(to: CGPoint(x: 0, y: 0)); ctx.addLine(to: CGPoint(x: width, y: 0))
        ctx.move(to: CGPoint(x: 0, y: height)); ctx.addLine(to: CGPoint(x: width, y: height))
        if style.spine != .left { ctx.move(to: CGPoint(x: 0, y: 0)); ctx.addLine(to: CGPoint(x: 0, y: height)) }
        if style.spine != .right { ctx.move(to: CGPoint(x: width, y: 0)); ctx.addLine(to: CGPoint(x: width, y: height)) }
        ctx.strokePath()
        return ctx.makeImage()
    }

    /// 這張書頁圖的紙大概是什麼顏色（掃描的老書常常偏黃）：四邊取樣，取比較亮的那一半平均
    static func paperColor(of image: CGImage) -> SIMD4<Float>? {
        let n = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let raw = ctx.data else { return nil }
        let p = raw.bindMemory(to: UInt8.self, capacity: n * n * 4)
        var all: [SIMD4<Float>] = []
        for y in 2 ..< n - 2 {
            for x in 2 ..< n - 2 {
                let o = (y * n + x) * 4
                all.append(SIMD4(Float(p[o + 2]), Float(p[o + 1]), Float(p[o]), 255) / 255)
            }
        }
        func light(_ c: SIMD4<Float>) -> Float { c.x * 0.299 + c.y * 0.587 + c.z * 0.114 }
        let sorted = all.sorted { light($0) > light($1) }
        // 深色背景時紙是暗的那一邊
        let mean = sorted.reduce(0) { $0 + light($1) } / Float(sorted.count)
        let part = mean > 0.35 ? sorted.prefix(sorted.count / 2) : sorted.suffix(sorted.count / 2)
        return part.reduce(SIMD4<Float>(repeating: 0), +) / Float(part.count)
    }
}

/// 畫好的書頁圖：最近用到的留著，翻回去不用重畫
@MainActor
final class PageImageCache {
    private struct Key: Hashable {
        var page: Int, width: Int, height: Int
        var style: PageImageStyle
    }

    private let source: PageImageSource
    private let queue = OperationQueue()
    private var images: [Key: CGImage] = [:]
    private var order: [Key] = []
    private var waiting: [Key: [CheckedContinuation<CGImage?, Never>]] = [:]
    /// 最多留多少（位元組）
    private let limit = 320 << 20
    private var used = 0

    init(source: PageImageSource) {
        self.source = source
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
    }

    func image(page: Int, width: Int, height: Int, style: PageImageStyle) async -> CGImage? {
        let key = Key(page: page, width: width, height: height, style: style)
        if let image = images[key] {
            touch(key)
            return image
        }
        return await withCheckedContinuation { c in
            if waiting[key] != nil {
                waiting[key]?.append(c)
                return
            }
            waiting[key] = [c]
            let source = self.source
            queue.addOperation {
                let image = PagePainter.image(source, page: page, width: width, height: height, style: style)
                Task { @MainActor in self.finish(key, image) }
            }
        }
    }

    private func finish(_ key: Key, _ image: CGImage?) {
        if let image {
            images[key] = image
            used += image.bytesPerRow * image.height
            touch(key)
            while used > limit, order.count > 6 {
                let old = order.removeFirst()
                if let i = images.removeValue(forKey: old) { used -= i.bytesPerRow * i.height }
            }
        }
        waiting.removeValue(forKey: key)?.forEach { $0.resume(returning: image) }
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
