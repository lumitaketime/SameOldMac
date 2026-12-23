import Foundation

/// 辨識出來的一行（直排時是一欄）
public struct ScanLine: Codable, Equatable, Sendable {
    public struct Candidate: Codable, Equatable, Sendable {
        public var text: String
        public var confidence: Double
        public init(text: String, confidence: Double) { self.text = text; self.confidence = confidence }
    }
    public var page: Int
    public var block: Int
    public var line: Int
    public var orientation: TextOrientation
    /// 相對座標 x、y、寬、高（0～1，原點在左上）
    public var bbox: [Double]
    public var engine: String
    public var candidates: [Candidate]

    public init(page: Int, block: Int, line: Int, orientation: TextOrientation, bbox: [Double], engine: String,
                candidates: [Candidate]) {
        self.page = page; self.block = block; self.line = line
        self.orientation = orientation; self.bbox = bbox; self.engine = engine; self.candidates = candidates
    }

    public var text: String { candidates.first?.text ?? "" }
    public var confidence: Double { candidates.first?.confidence ?? 0 }
}

/// 一頁的辨識結果（ocr/0001.json）
public struct ScanPage: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, picture, blank }
    public var page: Int
    public var width: Int
    public var height: Int
    public var kind: Kind
    public var orientation: TextOrientation
    public var charSize: Double
    public var lines: [ScanLine]
    /// 圖片區塊的相對座標
    public var pictures: [[Double]]
    public var seconds: Double
    /// 掃描歪了幾度（順時針為正）；座標都是轉正之後的
    public var skew: Double?

    public init(page: Int, width: Int, height: Int, kind: Kind, orientation: TextOrientation, charSize: Double,
                lines: [ScanLine], pictures: [[Double]], seconds: Double) {
        self.page = page; self.width = width; self.height = height; self.kind = kind
        self.orientation = orientation; self.charSize = charSize; self.lines = lines
        self.pictures = pictures; self.seconds = seconds
    }
}

/// 使用者在開始前可以改的選項
public struct MakeOptions: Codable, Equatable, Sendable {
    public enum Direction: String, Codable, Sendable, CaseIterable { case auto, horizontal, vertical }
    public var title: String
    public var author: String
    /// 原書的文字方向
    public var direction: Direction = .auto
    /// 輸出 EPUB 的版式：auto 是照原書
    public var layout: Direction = .auto
    /// 只做第幾頁到第幾頁（1 起算）；nil 是整本
    public var firstPage: Int?
    public var lastPage: Int?
    /// 要用哪些大模型；nil 是都不用
    public var ai: AIPlan?

    public init(title: String, author: String = "") {
        self.title = title
        self.author = author
    }
}

/// 辨識引擎交回來的一行，座標是輸入圖的像素（原點在左上）
public struct RecognizedLine: Sendable {
    public var rect: PixelRect
    public var candidates: [ScanLine.Candidate]
    public init(rect: PixelRect, candidates: [ScanLine.Candidate]) {
        self.rect = rect
        self.candidates = candidates
    }
}

/// 文字辨識引擎。App 用 Vision；測試時可以換成假的。
public protocol TextRecognizer: Sendable {
    var name: String { get }
    /// charSize：圖裡一個字大約幾個像素高
    func recognize(_ image: GrayImage, charSize: Double) throws -> [RecognizedLine]
}

/// 書頁的來源（PDF）
public protocol PageSource: Sendable {
    var pageCount: Int { get }
    /// 第幾頁（1 起算）的灰階圖，白底黑字
    func grayImage(page: Int) throws -> GrayImage
    /// 第幾頁某個範圍（相對座標）的彩色圖，給插圖和封面用
    func jpeg(page: Int, rect: [Double], maxDimension: Int) -> Data?
}

public enum MakeError: LocalizedError {
    case cannotOpen(String)
    case locked
    case noPages
    case badPage(Int)
    case cancelled
    case noText

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let n): return "「\(n)」不是能讀取的 PDF"
        case .locked: return "這份 PDF 有密碼，請先移除密碼"
        case .noPages: return "這份 PDF 沒有頁面，或頁碼範圍不對"
        case .badPage(let p): return "第 \(p) 頁讀不出來"
        case .cancelled: return "已停止"
        case .noText: return "沒有辨識出任何文字"
        }
    }
}
