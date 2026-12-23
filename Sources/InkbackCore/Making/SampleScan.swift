#if canImport(CoreText) && canImport(CoreGraphics)
import CoreGraphics
import CoreText
import Foundation

/// 產生假的掃描版 PDF 和標準答案，測試製書用。內文是《論語》原文（公有領域）。
/// 仿照真實素材：每頁 992×1440 像素（約 120 dpi）、只有黑白兩色、有書眉、頁碼、污點和一點歪斜。
public enum SampleScan {
    public struct Result {
        public var pdf: Data
        public var truth: String
        public var title: String
    }

    static let width = 992, height = 1440

    public static func make(vertical: Bool) -> Result? {
        let title = vertical ? "論語讀本直排" : "論語讀本橫排"
        let chapters = Lunyu.selected
        var truth = ""
        var images: [CGImage] = []
        if let cover = coverPage(title) { images.append(cover) }
        var number = 1
        for (i, pian) in chapters.enumerated() {
            let heading = "第\("一二三四五六七八九十".map(String.init)[i % 10])章　\(pian.name)"
            truth += heading + "\n" + pian.passages.joined(separator: "\n") + "\n"
            let text = attributed(heading: heading, paragraphs: pian.passages, vertical: vertical)
            let setter = CTFramesetterCreateWithAttributedString(text)
            var start = 0
            while start < CFAttributedStringGetLength(text) {
                guard let (image, used) = page(setter, start: start, vertical: vertical, number: number,
                                               header: number % 2 == 0 ? title : pian.name, picture: i == 1 && start == 0), used > 0 else { return nil }
                images.append(image)
                start += used
                number += 1
            }
        }
        guard let pdf = document(images) else { return nil }
        return Result(pdf: pdf, truth: truth, title: title)
    }

    // MARK: -

    private static func font(_ size: CGFloat, bold: Bool = false) -> CTFont {
        CTFontCreateWithName((bold ? "STSongti-TC-Bold" : "STSongti-TC-Regular") as CFString, size, nil)
    }

    private static func attributed(heading: String, paragraphs: [String], vertical: Bool) -> CFAttributedString {
        let out = NSMutableAttributedString()
        func add(_ s: String, size: CGFloat, bold: Bool, indent: CGFloat, spacing: CGFloat) {
            var first = indent, head = CGFloat(0), line = size * 1.7, after = spacing
            let style = withUnsafeBytes(of: &first) { f in withUnsafeBytes(of: &head) { h in withUnsafeBytes(of: &line) { l in withUnsafeBytes(of: &after) { a in
                let settings = [
                    CTParagraphStyleSetting(spec: .firstLineHeadIndent, valueSize: MemoryLayout<CGFloat>.size, value: f.baseAddress!),
                    CTParagraphStyleSetting(spec: .headIndent, valueSize: MemoryLayout<CGFloat>.size, value: h.baseAddress!),
                    CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: l.baseAddress!),
                    CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: l.baseAddress!),
                    CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size, value: a.baseAddress!),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            } } } }
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font(size, bold: bold),
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
            ]
            if vertical { attrs[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true }
            out.append(NSAttributedString(string: s + "\n", attributes: attrs))
        }
        add(heading, size: 38, bold: true, indent: vertical ? 60 : 200, spacing: 40)
        for p in paragraphs { add(p, size: 25, bold: false, indent: 50, spacing: 0) }
        return out
    }

    private static func context() -> CGContext? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(gray: 0, alpha: 1)
        return ctx
    }

    private static func label(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat, in ctx: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size)]))
        ctx.textPosition = CGPoint(x: x, y: CGFloat(height) - y)
        CTLineDraw(line, ctx)
    }

    private static func page(_ setter: CTFramesetter, start: Int, vertical: Bool, number: Int, header: String,
                             picture: Bool) -> (CGImage, Int)? {
        guard let ctx = context() else { return nil }
        ctx.saveGState()
        // 掃描時紙放歪一點點
        ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        ctx.rotate(by: (number % 2 == 0 ? 0.25 : -0.2) * .pi / 180)
        ctx.translateBy(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2)
        var rect = CGRect(x: 100, y: 120, width: CGFloat(width) - 200, height: CGFloat(height) - 250)
        if picture {
            // 上方放一張灰階漸層圖
            let r = CGRect(x: 250, y: CGFloat(height) - 480, width: 480, height: 340)
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0.15, 1, 0.75, 1], locations: [0, 1], count: 2) {
                ctx.saveGState()
                ctx.clip(to: r)
                ctx.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY), options: [])
                ctx.restoreGState()
            }
            if vertical { rect.size.height -= 400 } else { rect.size.height -= 390 }
        }
        let attributes = vertical ? [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary : nil
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: rect, transform: nil), attributes)
        CTFrameDraw(frame, ctx)
        label(header, x: number % 2 == 0 ? 100 : 700, y: 80, size: 19, in: ctx)
        label("\(number)", x: 485, y: 1390, size: 20, in: ctx)
        ctx.restoreGState()
        guard let image = degrade(ctx, keepGray: picture, seed: UInt64(number)) else { return nil }
        return (image, CTFrameGetVisibleStringRange(frame).length)
    }

    private static func coverPage(_ title: String) -> CGImage? {
        guard let ctx = context() else { return nil }
        ctx.setFillColor(gray: 0.35, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(gray: 0.95, alpha: 1)
        ctx.fill(CGRect(x: 180, y: 900, width: 632, height: 260))
        ctx.setFillColor(gray: 0, alpha: 1)
        label(title, x: 260, y: 430, size: 70, in: ctx)
        return ctx.makeImage()
    }

    /// 變成 1-bit 黑白，加上污點
    private static func degrade(_ ctx: CGContext, keepGray: Bool, seed: UInt64) -> CGImage? {
        guard let data = ctx.data else { return nil }
        let p = data.bindMemory(to: UInt8.self, capacity: width * height)
        if !keepGray {
            for i in 0 ..< width * height { p[i] = p[i] < 140 ? 0 : 255 }
        }
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        for _ in 0 ..< 500 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            p[Int((state >> 24) % UInt64(width * height))] = 0
        }
        return ctx.makeImage()
    }

    private static func document(_ images: [CGImage]) -> Data? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: CGFloat(width) * 0.6, height: CGFloat(height) * 0.6)
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        for image in images {
            pdf.beginPDFPage(nil)
            pdf.draw(image, in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return data as Data
    }
}
#endif
