#if canImport(Vision)
import CoreGraphics
import Foundation
import Vision

/// 用 Apple Vision 辨識橫排文字（M3）。完全在本機執行，不連網。
public struct VisionRecognizer: TextRecognizer {
    public var languages: [String]
    public var candidates: Int
    public var name: String { "vision" }

    public init(languages: [String] = ["zh-Hant", "en-US"], candidates: Int = 5) {
        self.languages = languages
        self.candidates = candidates
    }

    public func recognize(_ image: GrayImage, charSize: Double) throws -> [RecognizedLine] {
        guard image.width > 2, image.height > 2, let cg = image.cgImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false      // 中文不支援語言校正
        request.automaticallyDetectsLanguage = false
        request.minimumTextHeight = Float(min(0.05, max(0.002, 0.35 * charSize / Double(image.height))))
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let W = Double(image.width), H = Double(image.height)
        return (request.results ?? []).map { o in
            // Vision 的原點在左下
            let b = o.boundingBox
            let rect = PixelRect(x: Int(b.minX * W), y: Int((1 - b.maxY) * H), w: Int((b.width * W).rounded()), h: Int((b.height * H).rounded()))
            return RecognizedLine(rect: rect, candidates: o.topCandidates(candidates).map {
                .init(text: $0.string, confidence: (Double($0.confidence) * 1000).rounded() / 1000)
            })
        }
    }
}

extension GrayImage {
    public func cgImage() -> CGImage? {
        guard width > 0, height > 0, let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
#endif
