import Foundation

/// settings.json 的 ai 段落：新書與翻譯預設要用哪些大模型、本機模型的位址
public struct AISettings: Equatable, Sendable {
    public var plan: AIPlan
    /// 翻譯預設用哪一個；nil 是在這台 Mac 上轉換
    public var translate: AIChoice?
    /// 空字串：自動找 LM Studio 與 Ollama
    public var localServer: String
    /// 選單裡的 Claude 模型代號；空的用內建清單
    public var claudeModels: [String]

    public init(plan: AIPlan = AIPlan(), translate: AIChoice? = nil, localServer: String = "", claudeModels: [String] = []) {
        self.plan = plan
        self.translate = translate
        self.localServer = localServer
        self.claudeModels = claudeModels
    }

    private static func root(_ url: URL) -> [String: Any] { (try? Data(contentsOf: url)).flatMap(AIJSON.dictionary) ?? [:] }

    public static func load(_ url: URL) -> AISettings {
        guard let ai = root(url)["ai"] as? [String: Any] else { return AISettings() }
        // 0.3 版存的是「opus」這種別名，畫面上說不出是哪一版：換成寫明版本的代號（只換一次，之後自己選的別名不動）
        let old = (ai["models_version"] as? NSNumber)?.intValue ?? 1 < 2
        func choice(_ k: String) -> AIChoice? {
            guard let d = ai[k] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: d),
                  var c = try? JSONDecoder().decode(AIChoice.self, from: data) else { return nil }
            if old, c.provider == .claude { c.model = AIPrograms.versioned(c.model) }
            return c
        }
        return AISettings(plan: AIPlan(scan: choice("scan"), proof: choice("proof")), translate: choice("translate"),
                          localServer: ai["local_server"] as? String ?? "", claudeModels: ai["claude_models"] as? [String] ?? [])
    }

    /// 只改自己管的欄位，其他設定原樣保留
    public func save(to url: URL) throws {
        func object(_ c: AIChoice?) -> Any { c.map { ["provider": $0.provider.rawValue, "model": $0.model, "effort": $0.effort] } ?? NSNull() }
        var root = Self.root(url)
        var ai = root["ai"] as? [String: Any] ?? [:]
        ai["scan"] = object(plan.scan)
        ai["proof"] = object(plan.proof)
        ai["translate"] = object(translate)
        ai["local_server"] = localServer
        ai["claude_models"] = claudeModels
        ai["models_version"] = 2
        root["ai"] = ai
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
