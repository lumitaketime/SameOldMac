import Foundation

/// 可以翻成哪些語言
public enum TranslateTarget: String, Codable, CaseIterable, Sendable, Identifiable {
    case traditional = "zh-Hant"
    case simplified = "zh-Hans"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .traditional: return "繁體中文"
        case .simplified: return "簡體中文"
        case .english: return "英文"
        case .japanese: return "日文"
        case .korean: return "韓文"
        }
    }

    /// 寫進 EPUB 的語言代碼
    var tag: String {
        switch self {
        case .traditional: return "zh-Hant-TW"
        case .simplified: return "zh-Hans-CN"
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        }
    }

    public var isChinese: Bool { self == .traditional || self == .simplified }
    /// 可以直排、段首可以空兩格的語言
    var isVerticalScript: Bool { isChinese || self == .japanese }
    var script: ChineseConverter.Script? { self == .traditional ? .traditional : self == .simplified ? .simplified : nil }
}

/// 一次翻譯要怎麼做
public struct TranslateOptions: Codable, Equatable, Sendable {
    public var target: TranslateTarget
    /// 簡繁互換：轉完再請它檢查；其他語言：由它翻譯
    public var ai: AIChoice?
    /// 引號換成「」（或換回 “”）
    public var quotes: Bool
    /// 軟件 → 軟體
    public var taiwanWords: Bool
    /// 新書的書名；空的由程式轉換，或由 AI 翻譯
    public var title: String

    public init(target: TranslateTarget = .traditional, ai: AIChoice? = nil, quotes: Bool = true, taiwanWords: Bool = false, title: String = "") {
        (self.target, self.ai, self.quotes, self.taiwanWords, self.title) = (target, ai, quotes, taiwanWords, title)
    }

    var converter: ChineseConverter { ChineseConverter(target == .simplified ? .toSimplified : .toTraditional, quotes: quotes, taiwanWords: taiwanWords) }
}

/// 這本書翻成某種語言時，會怎麼做
public enum TranslateMethod: String, Codable, Sendable {
    /// 簡繁互換，在這台 Mac 上做
    case convert
    /// 簡繁互換，再請 AI 檢查
    case convertAndCheck
    /// 由 AI 翻譯
    case ai
}

public enum TranslateError: LocalizedError, Equatable {
    case nothingToDo(String)
    case needsAI(String)
    case missingSource

    public var errorDescription: String? {
        switch self {
        case .nothingToDo(let s): return "這本書已經是\(s)了"
        case .needsAI(let s): return "翻成\(s)需要選一個 AI 模型"
        case .missingSource: return "找不到要翻譯的書，請從書架重新開始"
        }
    }
}
