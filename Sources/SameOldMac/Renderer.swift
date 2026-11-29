import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// 原桌布在螢幕上的縮放方式（對應「系統設定 › 桌布」的選項）
enum WallpaperScaling: String, Sendable {
    case fill      // 填滿螢幕（預設）
    case fit       // 符合螢幕
    case fitDown   // 只縮小、不放大
    case stretch   // 延展以填滿
    case center    // 置中
}

/// 舊款 MacBook Pro 瀏海的外形（單位 pt）
/// 依實拍照片逐像素量測：寬高比約 5.8：1，下方圓角半徑約為高度的 0.35，
/// 上方與螢幕邊緣接合處的內凹弧半徑約為高度的 0.17。
struct NotchShape: Sendable {
    var width: CGFloat
    var height: CGFloat
    var bottomRadius: CGFloat
    var shoulderRadius: CGFloat

    /// 舊款 14／16 吋實體尺寸：約 37 × 6.4 mm（370 × 64 面板像素，254 ppi）
    static func classic(pointsPerMM ppm: CGFloat) -> NotchShape {
        NotchShape(width: 37.0 * ppm, height: 6.4 * ppm, bottomRadius: 2.24 * ppm, shoulderRadius: 1.1 * ppm)
    }

    /// 沒有實體尺寸資訊時：預設解析度下約 185 × 32 pt
    static let fallback = NotchShape(width: 185, height: 32, bottomRadius: 11.2, shoulderRadius: 5.4)
}

/// 產生一張新桌布所需的所有參數
struct RenderSpec: Sendable {
    var pixelWidth: Int
    var pixelHeight: Int
    var scale: CGFloat
    /// 選單列區域高度（pt）：全黑或半透明的範圍
    var bandHeight: CGFloat
    /// 靈動島 / 鏡頭在選單列中保留的水平範圍（pt，從螢幕左緣算起）
    var gap: ClosedRange<CGFloat>?
    var mode: HideMode
    /// 仿瀏海外形（已確保蓋得住鏡頭）
    var notch: NotchShape
    var scaling: WallpaperScaling
    /// 背景填色（sRGB）
    var fill: [Double]
    /// 半透明選單列用深色（深色模式）
    var darkMenuBar: Bool = false

    /// 用來判斷「設定有沒有變」的指紋
    var fingerprint: String {
        let g = gap.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "none"
        let n = String(format: "%.2f,%.2f,%.2f,%.2f", notch.width, notch.height, notch.bottomRadius, notch.shoulderRadius)
        let dark = mode.frosted ? (darkMenuBar ? "|dark" : "|light") : ""
        return "\(pixelWidth)x\(pixelHeight)@\(scale)|b\(bandHeight)|g\(g)|\(mode.rawValue)|n\(n)|\(scaling.rawValue)|f\(fill)\(dark)|v2"
    }
}

enum RenderError: LocalizedError {
    case cannotRead
    case cannotEncode

    var errorDescription: String? {
        switch self {
        case .cannotRead:
            return L("無法讀取這張桌布（影片型動態桌布不支援，請改用一般圖片）",
                     "Can't read this wallpaper (video/aerial wallpapers aren't supported)")
        case .cannotEncode:
            return L("無法產生新的桌布檔案", "Couldn't write the new wallpaper file")
        }
    }
}

enum Renderer {

    // MARK: - 檔案層級

    /// 讀取原桌布 → 合成 → 寫出。回傳實際寫出的檔案（.heic，或不支援 HEIC 時用 .png）。
    /// 動態桌布（多張 + apple_desktop 中繼資料）會逐張處理並保留中繼資料，所以仍會隨時間/深淺色變化。
    static func renderFile(source: URL, outputBase: URL, spec: RenderSpec) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil) else { throw RenderError.cannotRead }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { throw RenderError.cannotRead }

        let metadata = CGImageSourceCopyMetadataAtIndex(src, 0, nil)
        let heicOK = canEncode(UTType.heic)
        let dynamic = heicOK && count > 1 && hasDesktopMetadata(metadata)

        let type: UTType = heicOK ? .heic : .png
        let finalURL = outputBase.appendingPathExtension(type.preferredFilenameExtension ?? (heicOK ? "heic" : "png"))
        let dir = finalURL.deletingLastPathComponent()
        let tmpURL = dir.appendingPathComponent(".tmp-\(UUID().uuidString).\(finalURL.pathExtension)")

        guard let dest = CGImageDestinationCreateWithURL(tmpURL as CFURL, type.identifier as CFString,
                                                         dynamic ? count : 1, nil)
        else { throw RenderError.cannotEncode }

        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]

        do {
            if dynamic {
                for i in 0..<count {
                    try autoreleasepool {
                        guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { throw RenderError.cannotRead }
                        guard let out = render(img, spec: spec) else { throw RenderError.cannotEncode }
                        if i == 0, let metadata {
                            CGImageDestinationAddImageAndMetadata(dest, out, metadata, props as CFDictionary)
                        } else {
                            CGImageDestinationAddImage(dest, out, props as CFDictionary)
                        }
                    }
                }
            } else {
                guard let img = orientedImage(src) else { throw RenderError.cannotRead }
                guard let out = render(img, spec: spec) else { throw RenderError.cannotEncode }
                CGImageDestinationAddImage(dest, out, props as CFDictionary)
            }
            guard CGImageDestinationFinalize(dest) else { throw RenderError.cannotEncode }

            let fm = FileManager.default
            if fm.fileExists(atPath: finalURL.path) { try fm.removeItem(at: finalURL) }
            try fm.moveItem(at: tmpURL, to: finalURL)
            return finalURL
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
    }

    /// 單張圖：套用 EXIF 方向（相機拍的直式照片才不會躺著）
    private static func orientedImage(_ src: CGImageSource) -> CGImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxSide = max(w, h)
        if maxSide > 0 {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { return img }
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func canEncode(_ type: UTType) -> Bool {
        let ids = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return ids.contains(type.identifier)
    }

    /// macOS 動態桌布會在 XMP 裡放 apple_desktop:solar / h24 / apr 標籤
    static func hasDesktopMetadata(_ metadata: CGImageMetadata?) -> Bool {
        guard let metadata, let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] else { return false }
        return tags.contains { tag in
            (CGImageMetadataTagCopyPrefix(tag) as String?) == "apple_desktop"
        }
    }

    // MARK: - 影像合成

    /// 把原圖依縮放方式畫到「螢幕像素大小」的畫布上，再蓋上黑色區域。
    static func render(_ image: CGImage, spec: RenderSpec) -> CGImage? {
        let W = spec.pixelWidth, H = spec.pixelHeight
        guard W > 0, H > 0 else { return nil }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let preferred: CGColorSpace = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? srgb
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: preferred, bitmapInfo: bitmapInfo)
                ?? CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                             space: srgb, bitmapInfo: bitmapInfo)
        else { return nil }

        let canvas = CGSize(width: W, height: H)
        ctx.interpolationQuality = .high

        // 1. 背景填色
        let f = spec.fill.count == 3 ? spec.fill : [0, 0, 0]
        ctx.setFillColor(CGColor(srgbRed: f[0], green: f[1], blue: f[2], alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: canvas))

        // 2. 原桌布
        let imgSize = CGSize(width: image.width, height: image.height)
        ctx.draw(image, in: drawRect(image: imgSize, canvas: canvas, scaling: spec.scaling, scale: spec.scale))

        // 3. 半透明毛玻璃選單列（舊版 macOS 的樣子）
        if spec.mode.frosted {
            frost(ctx, width: W, height: H, bandPixels: spec.bandHeight * spec.scale,
                  blurPixels: 24 * spec.scale, dark: spec.darkMenuBar)
        }

        // 4. 黑色遮罩（以 pt 為單位繪製；CoreGraphics 原點在左下）
        ctx.scaleBy(x: spec.scale, y: spec.scale)
        let wPt = CGFloat(W) / spec.scale
        let hPt = CGFloat(H) / spec.scale
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))

        if spec.mode.drawsNotch {
            ctx.addPath(notchPath(rect: notchRect(spec: spec, canvasWidth: wPt, canvasHeight: hPt),
                                  bottomRadius: spec.notch.bottomRadius,
                                  shoulderRadius: spec.notch.shoulderRadius))
            ctx.fillPath()
        } else {
            ctx.fill(CGRect(x: -1, y: hPt - spec.bandHeight, width: wPt + 2, height: spec.bandHeight + 1))
        }
        return ctx.makeImage()
    }

    /// 把選單列範圍的桌布模糊後蓋上一層白（或黑），模擬舊版 macOS 的毛玻璃選單列
    private static func frost(_ ctx: CGContext, width W: Int, height H: Int,
                              bandPixels: CGFloat, blurPixels: CGFloat, dark: Bool) {
        guard let full = ctx.makeImage() else { return }
        // 多取一段，避免模糊時下緣變暗
        let cropH = min(CGFloat(H), (bandPixels + blurPixels * 3).rounded(.up))
        guard let strip = full.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(W), height: cropH)) else { return }
        let input = CIImage(cgImage: strip)
        let blurred = input.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(blurPixels) / 2)
            .cropped(to: input.extent)
        let ci = CIContext(options: [.cacheIntermediates: false])
        guard let out = ci.createCGImage(blurred, from: input.extent) else { return }

        let band = CGRect(x: 0, y: CGFloat(H) - bandPixels, width: CGFloat(W), height: bandPixels)
        ctx.saveGState()
        ctx.clip(to: band)
        ctx.draw(out, in: CGRect(x: 0, y: CGFloat(H) - cropH, width: CGFloat(W), height: cropH))
        ctx.setFillColor(dark ? CGColor(srgbRed: 0.08, green: 0.08, blue: 0.1, alpha: 0.45)
                              : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5))
        ctx.fill(band)
        ctx.restoreGState()
    }

    /// 與 macOS 一致的桌布縮放規則
    static func drawRect(image: CGSize, canvas: CGSize, scaling: WallpaperScaling, scale: CGFloat) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        let rw = canvas.width / image.width
        let rh = canvas.height / image.height
        let r: CGFloat
        switch scaling {
        case .stretch: return CGRect(origin: .zero, size: canvas)
        case .fill:    r = max(rw, rh)
        case .fit:     r = min(rw, rh)
        case .fitDown: r = min(1, min(rw, rh))
        case .center:  r = scale  // 以 pt 原始大小顯示
        }
        let size = CGSize(width: image.width * r, height: image.height * r)
        return CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// 仿瀏海的位置大小（pt）
    static func notchRect(spec: RenderSpec, canvasWidth: CGFloat, canvasHeight: CGFloat) -> CGRect {
        var cx = canvasWidth / 2
        if let gap = spec.gap { cx = (gap.lowerBound + gap.upperBound) / 2 }
        let w = spec.notch.width > 0 ? spec.notch.width : NotchShape.fallback.width
        let h = spec.notch.height > 0 ? spec.notch.height : NotchShape.fallback.height
        return CGRect(x: cx - w / 2, y: canvasHeight - h, width: w, height: h)
    }

    /// 舊款 MacBook Pro 的瀏海外形：下方兩個圓角＋上方與螢幕邊緣接合處的內凹弧（皆為正圓弧）
    static func notchPath(rect r: CGRect, bottomRadius: CGFloat, shoulderRadius: CGFloat) -> CGPath {
        let top = r.maxY, bottom = r.minY
        let x0 = r.minX, x1 = r.maxX
        let rb = max(0, min(bottomRadius, r.height / 2, r.width / 2))
        let rs = max(0, min(shoulderRadius, r.height / 2))
        let p = CGMutablePath()
        // 從左肩外側開始，沿螢幕上緣（多畫 1pt 到畫面外，避免邊緣出現細縫）
        p.move(to: CGPoint(x: x0 - rs, y: top + 1))
        p.addLine(to: CGPoint(x: x1 + rs, y: top + 1))
        p.addLine(to: CGPoint(x: x1 + rs, y: top))
        // 右肩：內凹弧
        p.addArc(tangent1End: CGPoint(x: x1, y: top), tangent2End: CGPoint(x: x1, y: bottom), radius: rs)
        // 右下圓角
        p.addArc(tangent1End: CGPoint(x: x1, y: bottom), tangent2End: CGPoint(x: x0, y: bottom), radius: rb)
        // 左下圓角
        p.addArc(tangent1End: CGPoint(x: x0, y: bottom), tangent2End: CGPoint(x: x0, y: top), radius: rb)
        // 左肩：內凹弧
        p.addArc(tangent1End: CGPoint(x: x0, y: top), tangent2End: CGPoint(x: x0 - rs, y: top), radius: rs)
        p.closeSubpath()
        return p
    }
}
