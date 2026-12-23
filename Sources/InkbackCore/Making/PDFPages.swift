#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

/// 從 PDF 取出書頁（M0）
public final class PDFPages: PageSource, @unchecked Sendable {
    private let document: CGPDFDocument
    private let lock = NSLock()      // CGPDFDocument 不能同時從兩個執行緒畫
    public let pageCount: Int

    public init(url: URL) throws {
        guard let doc = CGPDFDocument(url as CFURL) else { throw MakeError.cannotOpen(url.lastPathComponent) }
        if doc.isEncrypted, !doc.isUnlocked, !doc.unlockWithPassword("") { throw MakeError.locked }
        guard doc.numberOfPages > 0 else { throw MakeError.noPages }
        document = doc
        pageCount = doc.numberOfPages
    }

    /// PDF 裡的書名與作者（掃描檔通常沒有）
    public var documentInfo: (title: String?, author: String?) {
        func value(_ key: String) -> String? {
            guard let info = document.info else { return nil }
            var s: CGPDFStringRef?
            guard CGPDFDictionaryGetString(info, key, &s), let s, let text = CGPDFStringCopyTextString(s) else { return nil }
            let t = (text as String).trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return (value("Title"), value("Author"))
    }

    public func grayImage(page number: Int) throws -> GrayImage {
        lock.lock(); defer { lock.unlock() }
        guard let page = document.page(at: number) else { throw MakeError.badPage(number) }
        let size = displaySize(page)
        let scale = pixelScale(page, size: size)
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        var pixels = [UInt8](repeating: 255, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            draw(page, size: size, scale: scale, in: ctx, width: w, height: h)
            return true
        }
        guard ok else { throw MakeError.badPage(number) }
        let image = GrayImage(width: w, height: h, pixels: pixels)
        // 有些 PDF 的頁面是黑底白字：幾乎只有黑白兩色、而且黑的佔大半，就反過來
        let hist = image.histogram
        let dark = hist[0 ..< 70].reduce(0, +), light = hist[186...].reduce(0, +), total = w * h
        if dark > total * 6 / 10, dark + light > total * 85 / 100 { return image.inverted() }
        return image
    }

    public func jpeg(page number: Int, rect: [Double], maxDimension: Int) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let page = document.page(at: number), rect.count == 4 else { return nil }
        let size = displaySize(page)
        var scale = pixelScale(page, size: size)
        let longest = max(size.width * rect[2], size.height * rect[3]) * scale
        if longest > CGFloat(maxDimension) { scale *= CGFloat(maxDimension) / longest }
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        draw(page, size: size, scale: scale, in: ctx, width: w, height: h)
        guard let full = ctx.makeImage() else { return nil }
        let crop = CGRect(x: rect[0] * Double(w), y: rect[1] * Double(h), width: rect[2] * Double(w), height: rect[3] * Double(h)).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard crop.width >= 1, crop.height >= 1, let part = full.cropping(to: crop) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, part, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: -

    /// 頁面轉正之後的大小（點）
    private func displaySize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    private func draw(_ page: CGPDFPage, size: CGSize, scale: CGFloat, in ctx: CGContext, width: Int, height: Int) {
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.saveGState()
        ctx.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }

    /// 一點等於幾個像素：跟頁面裡最大的那張掃描圖一樣，不放大也不縮小
    private func pixelScale(_ page: CGPDFPage, size: CGSize) -> CGFloat {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return 1 }
        var best = CGSize.zero
        if let dict = page.dictionary { Self.largestImage(in: dict, depth: 0, best: &best) }
        var pixels = max(best.width, best.height)
        // 沒有掃描圖（文字型 PDF）或圖太小：用 300 dpi
        if pixels < 900 { pixels = max(pixels, longest / 72 * 300) }
        return min(max(pixels, 900), 4400) / longest
    }

    private final class Box { var size = CGSize.zero; let depth: Int; init(_ d: Int) { depth = d } }

    private static func largestImage(in dict: CGPDFDictionaryRef, depth: Int, best: inout CGSize) {
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        guard depth < 4, CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return }
        let box = Box(depth)
        CGPDFDictionaryApplyFunction(objects, { _, object, info in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream) else { return }
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(d, "Subtype", &name), let name else { return }
            switch String(cString: name) {
            case "Image":
                var w: CGPDFInteger = 0, h: CGPDFInteger = 0
                CGPDFDictionaryGetInteger(d, "Width", &w)
                CGPDFDictionaryGetInteger(d, "Height", &h)
                if CGFloat(w) * CGFloat(h) > box.size.width * box.size.height { box.size = CGSize(width: w, height: h) }
            case "Form":
                var inner = box.size
                PDFPages.largestImage(in: d, depth: box.depth + 1, best: &inner)
                if inner.width * inner.height > box.size.width * box.size.height { box.size = inner }
            default: break
            }
        }, Unmanaged.passUnretained(box).toOpaque())
        if box.size.width * box.size.height > best.width * best.height { best = box.size }
    }
}
#endif
