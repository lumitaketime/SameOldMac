import Foundation

/// 這台 Mac 上有哪些大模型可以用：找程式、看有沒有登入、列出模型
public enum AIPrograms {
    public enum State: Equatable, Sendable {
        /// 沒安裝（本機模型：沒打開）
        case missing
        case signedOut
        case ready(models: [AIModelOption], detail: String)

        public var isReady: Bool { if case .ready = self { return true } else { return false } }
        public var models: [AIModelOption] { if case .ready(let m, _) = self { return m } else { return [] } }
    }

    /// 命令列程式的位置
    public static func locate(_ p: AIProvider, home: String = NSHomeDirectory()) -> URL? {
        let fm = FileManager.default
        func first(_ paths: [String]) -> URL? { paths.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) } }
        func usual(_ name: String) -> [String] {
            ["\(home)/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "\(home)/.npm-global/bin/\(name)", "\(home)/.bun/bin/\(name)"]
        }
        switch p {
        case .claude:
            if let u = first(usual("claude") + ["\(home)/.claude/local/claude"]) { return u }
            // Claude App 內附的那一份，新版優先
            let root = "\(home)/Library/Application Support/Claude/claude-code"
            let versions = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            return first(versions.flatMap { ["\(root)/\($0)/claude.app/Contents/MacOS/claude", "\(root)/\($0)/claude"] })
        case .chatgpt:
            let apps = ["/Applications", "\(home)/Applications"].flatMap { d in ["ChatGPT", "Codex"].map { "\(d)/\($0).app/Contents/Resources" } }
            return first(apps.flatMap { ["\($0)/codex-cli/bin/codex", "\($0)/codex"] } + usual("codex"))
        case .gemini:
            return first(usual("agy"))
        case .local:
            return nil
        }
    }

    /// 檢查一家：裝了沒、登入了沒、有哪些模型
    public static func check(_ p: AIProvider, localServer: String = "") async -> State {
        if p == .local {
            guard let found = await LocalAI.find(preferred: localServer) else { return .missing }
            return .ready(models: found.models, detail: LocalAI.serverName(found.server))
        }
        return await Task.detached(priority: .userInitiated) {
            guard let program = locate(p) else { return State.missing }
            switch p {
            case .claude:
                let r = output(program, ["auth", "status", "--json"])
                guard AIJSON.object(in: r.text).flatMap(AIJSON.dictionary)?["loggedIn"] as? Bool == true else { return .signedOut }
                return .ready(models: claudeModels(), detail: p.programName)
            case .chatgpt:
                let t = output(program, ["login", "status"]).text.lowercased()
                guard t.contains("logged in"), !t.contains("not logged in") else { return .signedOut }
                return .ready(models: savedCodexModels(), detail: p.programName)
            case .gemini:
                let list = geminiModels(output(program, ["models"], timeout: 30).text)
                return list.isEmpty ? .signedOut : .ready(models: list, detail: p.programName)
            case .local:
                return .missing
            }
        }.value
    }

    /// 打開瀏覽器登入，等使用者完成。回傳登入後的狀態。
    public static func signIn(_ p: AIProvider) async -> State {
        guard let program = locate(p) else { return .missing }
        let arguments: [String]
        switch p {
        case .claude: arguments = ["auth", "login", "--claudeai"]
        case .chatgpt, .gemini: arguments = ["login"]
        case .local: return .missing
        }
        _ = await Task.detached { output(program, arguments, timeout: 300) }.value
        return await check(p)
    }

    /// 依選擇建立可以發問的大模型。找不到、沒登入會丟出說明。
    public static func service(for choice: AIChoice, localServer: String = "") async throws -> AIService {
        if choice.provider == .local {
            guard let found = await LocalAI.find(preferred: localServer) else { throw AIError.localNotRunning }
            var c = choice
            if c.model.isEmpty || !found.models.contains(where: { $0.id == c.model }) {
                guard let m = found.models.first else { throw AIError.localNoModel }
                c.model = m.id
            }
            return LocalAI(choice: c, server: found.server)
        }
        guard let program = locate(choice.provider) else { throw AIError.notInstalled(choice.provider) }
        var c = choice
        // 選「預設」：指名用清單上的第一個，畫面上才說得出是哪一個模型
        if c.provider == .chatgpt, c.model.isEmpty, let first = savedCodexModels().first(where: { !$0.id.isEmpty }) { c.model = first.id }
        return CommandLineAI(choice: c, program: program)
    }

    // MARK: - 模型清單

    static let efforts = ["low", "medium", "high"]

    /// 內建的 Claude 清單。有新版時，在 settings.json 的 ai.claude_models 換掉就好。
    public static let builtInClaude = [
        AIModelOption(id: "claude-opus-5-6", name: "Claude Opus 5.6", note: "建議", efforts: efforts),
        AIModelOption(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", note: "較省用量", efforts: efforts),
        AIModelOption(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", note: "最快、最省", efforts: efforts),
        AIModelOption(id: "claude-fable-5-2", name: "Claude Fable 5.2", note: "能力最強、最耗用量", efforts: efforts),
    ]

    /// settings.json 指定的 Claude 模型代號；空的就用內建清單
    public static var claudeOverride: [String] = []

    static func claudeModels() -> [AIModelOption] {
        let mine = claudeOverride.filter { !$0.isEmpty }.map { id in
            builtInClaude.first { $0.id == id } ?? AIModelOption(id: id, name: AIModelNames.name(id, .claude), efforts: efforts)
        }
        return (mine.isEmpty ? builtInClaude : mine) + [AIModelOption(id: "opus", name: "最新的 Opus", note: "有新版就自動換", efforts: efforts)]
    }

    /// 「opus」→「claude-opus-5-6」；不是別名就原樣
    static func versioned(_ alias: String) -> String {
        guard AIModelNames.claudeAliases.contains(alias) else { return alias }
        return builtInClaude.first { $0.id.hasPrefix("claude-\(alias)-") }?.id ?? alias
    }

    static func savedCodexModels() -> [AIModelOption] {
        let cache = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/models_cache.json")
        return codexModels((try? Data(contentsOf: cache)) ?? Data())
    }

    /// Codex 自己存的清單（~/.codex/models_cache.json）
    static func codexModels(_ data: Data) -> [AIModelOption] {
        let list = AIJSON.dictionary(data)?["models"] as? [[String: Any]] ?? []
        let shown = list.filter { $0["visibility"] as? String ?? "list" == "list" }.enumerated().sorted {
            let a = ($0.element["priority"] as? NSNumber)?.intValue ?? 999, b = ($1.element["priority"] as? NSNumber)?.intValue ?? 999
            return (a, $0.offset) < (b, $1.offset)
        }.map(\.element)
        let models = shown.compactMap { m -> AIModelOption? in
            guard let slug = m["slug"] as? String else { return nil }
            let levels = (m["supported_reasoning_levels"] as? [[String: Any]])?.compactMap { $0["effort"] as? String }.filter(efforts.contains) ?? efforts
            let sees = (m["input_modalities"] as? [String])?.contains("image") ?? true
            return AIModelOption(id: slug, name: m["display_name"] as? String ?? slug, efforts: levels, seesImages: sees)
        }
        return [AIModelOption(id: "", name: "預設", note: models.first.map { "目前是 \($0.name)" } ?? "由 ChatGPT 決定", efforts: efforts)] + models
    }

    /// `agy models` 的輸出：每行「代號<Tab>名稱」，代號結尾是思考程度
    static func geminiModels(_ text: String) -> [AIModelOption] {
        let models = text.split(separator: "\n").compactMap { line -> AIModelOption? in
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard let slug = parts.first.map(String.init), slug.contains("-"), slug.first?.isLetter == true, slug == slug.lowercased(),
                  slug.hasPrefix("gemini") || line.contains("\t") else { return nil }
            let name = line.split(separator: "\t").dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } ?? slug
            return AIModelOption(id: slug, name: name.isEmpty ? slug : name)
        }
        return models.isEmpty ? [] : [AIModelOption(id: "", name: "預設", note: "由 Antigravity 決定")] + models
    }

    /// 執行一個很快就結束的指令，拿它印出來的文字
    static func output(_ program: URL, _ arguments: [String], timeout: TimeInterval = 20) -> (code: Int32, text: String) {
        guard let folder = try? AIFolder.make() else { return (-1, "") }
        defer { AIFolder.remove(folder) }
        guard let r = try? ProgramRun(program: program, arguments: arguments, input: Data(), work: folder, files: folder).wait(timeout: timeout) else { return (-1, "") }
        return (r.code, String(decoding: r.output + Data("\n".utf8) + r.errors, as: UTF8.self))
    }
}
