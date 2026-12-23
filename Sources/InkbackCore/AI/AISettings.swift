import Foundation

/// settings.json 的 ai 段落：新書預設要用哪些大模型、本機模型的位址
public struct AISettings: Equatable, Sendable {
    public var plan: AIPlan
    /// 空字串：自動找 LM Studio 與 Ollama
    public var localServer: String

    public init(plan: AIPlan = AIPlan(), localServer: String = "") {
        self.plan = plan
        self.localServer = localServer
    }

    private static func root(_ url: URL) -> [String: Any] { (try? Data(contentsOf: url)).flatMap(AIJSON.dictionary) ?? [:] }

    public static func load(_ url: URL) -> AISettings {
        guard let ai = root(url)["ai"] as? [String: Any] else { return AISettings() }
        func choice(_ k: String) -> AIChoice? {
            guard let d = ai[k] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: d) else { return nil }
            return try? JSONDecoder().decode(AIChoice.self, from: data)
        }
        return AISettings(plan: AIPlan(scan: choice("scan"), proof: choice("proof")), localServer: ai["local_server"] as? String ?? "")
    }

    /// 只改 ai 段落，其他設定原樣保留
    public func save(to url: URL) throws {
        func object(_ c: AIChoice?) -> Any { c.map { ["provider": $0.provider.rawValue, "model": $0.model, "effort": $0.effort] } ?? NSNull() }
        var root = Self.root(url)
        root["ai"] = ["scan": object(plan.scan), "proof": object(plan.proof), "local_server": localServer] as [String: Any]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
