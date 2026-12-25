import Foundation

/// 可以選的大模型來源（SPEC 第 3 節）
public enum AIProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, chatgpt, gemini, local
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .gemini: return "Gemini"
        case .local: return "本機模型"
        }
    }

    /// 內容會送給誰；本機模型不會送出去
    public var company: String? {
        switch self {
        case .claude: return "Anthropic"
        case .chatgpt: return "OpenAI"
        case .gemini: return "Google"
        case .local: return nil
        }
    }

    public var isOnline: Bool { self != .local }

    /// 在這台 Mac 上執行的程式
    public var programName: String {
        switch self {
        case .claude: return "Claude Code"
        case .chatgpt: return "Codex"
        case .gemini: return "Antigravity CLI"
        case .local: return "LM Studio 或 Ollama"
        }
    }

    /// 還沒安裝時去哪裡下載
    public var downloadPage: URL {
        switch self {
        case .claude: return URL(string: "https://claude.com/product/claude-code")!
        case .chatgpt: return URL(string: "https://chatgpt.com/download")!
        case .gemini: return URL(string: "https://antigravity.google/product/antigravity-cli")!
        case .local: return URL(string: "https://lmstudio.ai")!
        }
    }
}

/// 選好的一個大模型。model 留空：用那個程式的預設模型。
public struct AIChoice: Codable, Equatable, Hashable, Sendable {
    public var provider: AIProvider
    public var model: String
    public var effort: String

    public init(provider: AIProvider, model: String = "", effort: String = "") {
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(AIProvider.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? ""
    }

    /// 「claude」「claude:sonnet」「local:qwen/qwen3.8-27b」
    public init?(argument: String) {
        let parts = argument.split(separator: ":", maxSplits: 1).map(String.init)
        guard let p = parts.first.flatMap({ AIProvider(rawValue: $0.lowercased()) }) else { return nil }
        self.init(provider: p, model: parts.count > 1 ? parts[1] : AIChoice.standard(p).model, effort: AIChoice.standard(p).effort)
    }

    /// 第一次選到某一家時用的模型
    public static func standard(_ p: AIProvider) -> AIChoice {
        AIChoice(provider: p, model: p == .claude ? AIPrograms.builtInClaude[0].id : "", effort: p == .claude || p == .chatgpt ? "medium" : "")
    }
}

/// 一本書要用哪些大模型；nil 是不使用
public struct AIPlan: Codable, Equatable, Sendable {
    /// 看圖核對（協助辨識）
    public var scan: AIChoice?
    /// 糾錯（只看文字）
    public var proof: AIChoice?

    public init(scan: AIChoice? = nil, proof: AIChoice? = nil) {
        self.scan = scan
        self.proof = proof
    }

    public var isEmpty: Bool { scan == nil && proof == nil }
}

/// 模型選單裡的一項
public struct AIModelOption: Identifiable, Hashable, Sendable {
    /// 交給程式的名稱
    public let id: String
    public let name: String
    public var note: String
    public var efforts: [String]
    public var seesImages: Bool

    public init(id: String, name: String, note: String = "", efforts: [String] = [], seesImages: Bool = true) {
        self.id = id; self.name = name; self.note = note; self.efforts = efforts; self.seesImages = seesImages
    }

    /// 「google/gemma-4-26b」→「gemma-4-26b」
    public static func shortName(_ id: String) -> String { id.split(separator: "/").last.map(String.init) ?? id }

    public static func effortName(_ e: String) -> String {
        switch e {
        case "low": return "低（快、省用量）"
        case "medium": return "中"
        case "high": return "高（慢、耗用量）"
        default: return e
        }
    }
}

public struct AIRequest: Sendable {
    public var system: String
    public var prompt: String
    /// 書頁圖（JPEG）
    public var image: Data?
    /// 回答必須符合的 JSON Schema
    public var schema: String
    public var timeout: TimeInterval

    public init(system: String, prompt: String, image: Data? = nil, schema: String, timeout: TimeInterval = 600) {
        self.system = system; self.prompt = prompt; self.image = image; self.schema = schema; self.timeout = timeout
    }
}

public struct AIUsage: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public init(input: Int = 0, output: Int = 0) { self.input = input; self.output = output }
    public var total: Int { input + output }
    public static func + (a: AIUsage, b: AIUsage) -> AIUsage { AIUsage(input: a.input + b.input, output: a.output + b.output) }

    /// 「12.8 萬 token」
    public var text: String {
        total >= 10000 ? String(format: "%.1f 萬 token", Double(total) / 10000) : "\(total) token"
    }
}

public struct AIReply: Sendable {
    /// 符合 schema 的 JSON
    public var json: Data
    public var usage: AIUsage
    /// 程式回報的實際模型代號；沒有回報就是 nil
    public var model: String?
    public init(json: Data, usage: AIUsage = AIUsage(), model: String? = nil) { self.json = json; self.usage = usage; self.model = model }
}

/// 能回答問題的大模型。測試時可以換成假的。
public protocol AIService: AnyObject, Sendable {
    var choice: AIChoice { get }
    /// 可以同時問幾題
    var parallel: Int { get }
    func ask(_ request: AIRequest) throws -> AIReply
    func cancel()
}

public enum AIError: LocalizedError, Equatable {
    case notInstalled(AIProvider)
    case signedOut(AIProvider)
    case limit(AIProvider, String)
    case modelRefused(AIProvider, String)
    case outdated(AIProvider)
    case localNotRunning
    case localNoModel
    case cannotSee(String)
    case network(AIProvider)
    case timedOut(AIProvider)
    case badAnswer(AIProvider)
    case failed(AIProvider, String)
    case cancelled

    /// 再問一次可能就好了
    public var isWorthRetrying: Bool {
        switch self {
        case .network, .timedOut, .badAnswer, .failed: return true
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let p): return p == .local ? "找不到 LM Studio 或 Ollama" : "這台 Mac 還沒安裝 \(p.programName)（用來連 \(p.name)）"
        case .signedOut(let p): return "\(p.name) 還沒登入，或登入已過期。請到「設定 → AI」按「登入」"
        case .limit(let p, let s): return "\(p.name) 的用量到上限了，過一陣子再繼續，或換另一家。" + (s.isEmpty ? "" : "（\(s)）")
        case .modelRefused(let p, let s): return "你的 \(p.name) 方案不能用這個模型，請換一個。" + (s.isEmpty ? "" : "（\(s)）")
        case .outdated(let p): return "\(p.programName) 的版本太舊，請先更新"
        case .localNotRunning: return "連不到本機模型。請打開 LM Studio（或 Ollama）並啟動伺服器"
        case .localNoModel: return "LM Studio 或 Ollama 裡沒有可以用的模型，請先下載並載入一個"
        case .cannotSee(let m): return "「\(m)」不能看圖片，請換一個能看圖的模型"
        case .network(let p): return p == .local ? "和本機模型的連線中斷" : "連不上 \(p.name)，請檢查網路"
        case .timedOut(let p): return "\(p.name) 太久沒有回答"
        case .badAnswer(let p): return "\(p.name) 的回答不符合格式"
        case .failed(let p, let s): return "\(p.name) 發生錯誤" + (s.isEmpty ? "" : "：\(s)")
        case .cancelled: return "已停止"
        }
    }

    /// 從程式的錯誤訊息判斷是哪一種問題
    static func classify(_ p: AIProvider, _ message: String) -> AIError {
        let t = message.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        let short = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        if has("unknown option", "unexpected argument", "flags provided but not defined", "unknown flag", "requires a newer version", "please update", "please upgrade to the latest") {
            return .outdated(p)
        }
        if has("usage limit", "hit your", "rate limit", "rate_limit", "ratelimit", "429", "quota", "out of credits", "credit balance", "too many requests",
               "limit reached", "resource_exhausted", "resource exhausted", "billing_error") { return .limit(p, short) }
        if has("not logged in", "not signed in", "please sign in", "please run /login", "/login", "401", "oauth", "unauthorized", "authentication", "refresh token",
               "token has expired", "log in, then retry") { return .signedOut(p) }
        if t.contains("model"), has("not supported", "not available", "isn't available", "does not exist", "not found", "don't have access", "do not have access",
                                    "unavailable", "unknown model", "invalid model", "may not exist") { return .modelRefused(p, short) }
        if has("waiting for network", "connection failed", "connection refused", "connection error", "network error", "could not resolve", "enotfound", "econnrefused",
               "econnreset", "offline", "unable to connect", "error sending request") { return .network(p) }
        return .failed(p, short)
    }
}

/// 從大模型的文字裡取出 JSON（有些模型會包在 ``` 裡或先說幾句話）
enum AIJSON {
    static func object(in text: String) -> Data? {
        var s = text
        // 本機模型的思考過程
        while let a = s.range(of: "<think>"), let b = s.range(of: "</think>", range: a.upperBound ..< s.endIndex) {
            s.removeSubrange(a.lowerBound ..< b.upperBound)
        }
        if let b = s.range(of: "</think>") { s = String(s[b.upperBound...]) }
        if valid(Data(s.utf8)) { return Data(s.utf8) }
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        let inner = Data(s[a ... b].utf8)
        return valid(inner) ? inner : nil
    }

    private static func valid(_ d: Data) -> Bool { (try? JSONSerialization.jsonObject(with: d)) is [String: Any] }

    static func dictionary(_ d: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
}
