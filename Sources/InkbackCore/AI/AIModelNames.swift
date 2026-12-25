import Foundation

/// 把模型代號寫成人看得懂的名稱：「claude-opus-5-6」→「Claude Opus 5.6」
public enum AIModelNames {
    /// Claude Code 認得的別名，指向當時最新的版本
    static let claudeAliases: Set<String> = ["opus", "sonnet", "haiku", "fable"]

    public static func name(_ id: String, _ provider: AIProvider) -> String {
        let id = base(id)
        guard !id.isEmpty else { return provider == .local ? "本機模型" : "\(provider.name) 預設模型" }
        switch provider {
        case .claude: return claude(id)
        case .chatgpt, .gemini: return words(id)
        case .local: return AIModelOption.shortName(id)
        }
    }

    /// 去掉「[1m]」這種設定用的尾巴
    static func base(_ id: String) -> String {
        id.firstIndex(of: "[").map { String(id[..<$0]) } ?? id
    }

    private static func claude(_ id: String) -> String {
        if claudeAliases.contains(id) {
            // 用過就知道現在是哪一版
            if let real = actual(.claude, id) { return claude(real) }
            return "Claude \(id.capitalized)（最新版）"
        }
        // 也可能帶著代理商的前綴
        guard let at = id.range(of: "claude-") else { return id }
        var parts = id[at.upperBound...].split(separator: "-").map(String.init)
        // 結尾的日期
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        let family = parts.filter { Int($0) == nil }.map(\.capitalized)
        let version = parts.filter { Int($0) != nil }.joined(separator: ".")
        return (["Claude"] + family + (version.isEmpty ? [] : [version])).joined(separator: " ")
    }

    /// 「gpt-5.3-codex」→「GPT-5.3 Codex」、「gemini-3.5-pro-high」→「Gemini 3.5 Pro High」
    private static func words(_ id: String) -> String {
        var parts = AIModelOption.shortName(id).split(separator: "-").map(String.init)
        if parts.first?.lowercased() == "gpt", parts.count > 1 {
            parts.replaceSubrange(0 ... 1, with: ["GPT-" + parts[1]])
        }
        return parts.map { $0.first?.isLowercase == true ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }.joined(separator: " ")
    }

    // MARK: - 實際回答的模型

    private static let lock = NSLock()
    private static var seen: [String: String] = [:]

    /// 記下「選了 asked，實際回答的是 real」
    static func remember(_ provider: AIProvider, asked: String, real: String?) {
        guard let real, !real.isEmpty else { return }
        lock.lock(); seen["\(provider.rawValue):\(asked)"] = base(real); lock.unlock()
    }

    static func actual(_ provider: AIProvider, _ asked: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return seen["\(provider.rawValue):\(asked)"]
    }

    static func forgetAll() { lock.lock(); seen = [:]; lock.unlock() }
}

extension AIChoice {
    /// 「Claude Opus 5.6」。選「預設」或別名、而且問過一次之後，是實際回答的那個模型。
    public var modelName: String { AIModelNames.name(AIModelNames.actual(provider, model) ?? model, provider) }

    /// 給人看的說明：本機模型另外註明
    public var label: String { provider == .local ? "\(modelName)（本機）" : modelName }

    /// 換成實際回答的模型
    func answered(by real: String?) -> AIChoice {
        guard let real, !real.isEmpty else { return self }
        var c = self
        c.model = AIModelNames.base(real)
        return c
    }
}

/// 問一句最短的話，確認現在回答的是哪一個模型
public enum AICheck {
    public struct Result: Equatable, Sendable {
        public var modelName: String
        public var seconds: Double
    }

    static let schema = #"{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}"#

    public static func run(_ service: AIService) throws -> Result {
        let start = Date()
        let reply = try service.ask(AIRequest(system: "你是連線測試。", prompt: "請回答 ok 是 true。", schema: schema, timeout: 120))
        return Result(modelName: service.choice.answered(by: reply.model).label, seconds: Date().timeIntervalSince(start))
    }
}
