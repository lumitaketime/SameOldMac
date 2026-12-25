import Foundation

/// 透過官方的命令列程式使用 Claude（Claude Code）、ChatGPT（Codex）、Gemini（Antigravity CLI）。
/// 用的是使用者在那個程式裡登入的方案；Inkback 不碰登入資料。參數都集中在這個檔案。
public final class CommandLineAI: AIService, @unchecked Sendable {
    public let choice: AIChoice
    public let parallel = 3
    let program: URL
    private let lock = NSLock()
    private var running: [ProgramRun] = []
    private var stopped = false

    public init(choice: AIChoice, program: URL) {
        self.choice = choice
        self.program = program
    }

    public func cancel() {
        lock.lock()
        stopped = true
        let list = running
        lock.unlock()
        list.forEach { $0.stop() }
    }

    public func ask(_ request: AIRequest) throws -> AIReply {
        // 每一題一個用完就刪的資料夾：裡面有書頁圖和書的文字
        let folder = try AIFolder.make()
        defer { AIFolder.remove(folder) }
        let work = folder.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let call = try Self.invocation(choice, request, work: work)
        let run = ProgramRun(program: program, arguments: call.arguments, input: call.input, work: work, files: folder)
        lock.lock()
        if stopped { lock.unlock(); throw AIError.cancelled }
        running.append(run)
        lock.unlock()
        defer {
            lock.lock()
            running.removeAll { $0 === run }
            lock.unlock()
        }
        let result: ProgramRun.Result
        do {
            result = try run.wait(timeout: request.timeout)
        } catch {
            throw AIError.failed(choice.provider, error.localizedDescription)
        }
        lock.lock(); let cancelled = stopped; lock.unlock()
        if cancelled { throw AIError.cancelled }
        if result.timedOut {
            // Codex 沒有網路時會一直重試，不會自己結束
            let said = AIError.classify(choice.provider, String(decoding: result.output.suffix(2000), as: UTF8.self))
            throw said == .network(choice.provider) ? said : AIError.timedOut(choice.provider)
        }
        let reply = try Self.parse(choice.provider, output: result.output, errors: result.errors, code: result.code, needsImage: request.image != nil)
        AIModelNames.remember(choice.provider, asked: choice.model, real: reply.model)
        return reply
    }

    // MARK: - 參數

    struct Invocation {
        var arguments: [String]
        var input: Data
    }

    static func invocation(_ choice: AIChoice, _ r: AIRequest, work: URL) throws -> Invocation {
        switch choice.provider {
        case .claude:
            var content: [[String: Any]] = []
            if let image = r.image {
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]])
            }
            content.append(["type": "text", "text": r.prompt])
            var line = try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": content] as [String: Any]])
            line.append(0x0A)
            var a = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
                     // 不載入使用者自己的設定、技能、MCP，也不給任何工具
                     "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--tools", "", "--permission-mode", "dontAsk",
                     "--system-prompt", r.system, "--json-schema", r.schema]
            if !choice.model.isEmpty { a += ["--model", choice.model] }
            if !choice.effort.isEmpty { a += ["--effort", choice.effort] }
            return Invocation(arguments: a, input: line)

        case .chatgpt:
            let schema = work.appendingPathComponent("schema.json")
            try Data(r.schema.utf8).write(to: schema)
            var a = ["exec", "--json", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "-s", "read-only", "-C", work.path,
                     "--output-schema", schema.path]
            // -i 後面可以接好幾個檔案，所以不能放在最後
            if let image = r.image {
                let file = work.appendingPathComponent("page.jpg")
                try image.write(to: file)
                a += ["-i", file.path]
            }
            a += ["-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\""]
            if !choice.model.isEmpty { a += ["-m", choice.model] }
            if !choice.effort.isEmpty { a += ["-c", "model_reasoning_effort=\"\(choice.effort)\""] }
            a.append("-")
            return Invocation(arguments: a, input: Data((r.system + "\n\n" + r.prompt).utf8))

        case .gemini:
            var prompt = r.system + "\n\n" + r.prompt
            var settings: [String: Any] = ["permissions": ["deny": ["command(*)", "write_file(*)"]]]
            if let image = r.image {
                let file = work.appendingPathComponent("page.jpg")
                try image.write(to: file)
                prompt = "先用 read_file 讀這張書頁圖片，再回答：\(file.path)\n\n" + prompt
                settings = ["permissions": ["allow": ["read_file(\(work.path))"], "deny": ["command(*)", "write_file(*)"]]]
            }
            let json = try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
            var a = ["-p", prompt, "--output-format", "stream-json", "--json-schema", r.schema, "--disable-slash-commands",
                     "--settings", String(decoding: json, as: UTF8.self)]
            if !choice.model.isEmpty { a += ["--model", choice.model] }
            return Invocation(arguments: a, input: Data())

        case .local:
            throw AIError.failed(.local, "")
        }
    }

    /// 環境變數：補上常見的程式位置，拿掉 API 金鑰（要用的是登入的方案，不是按量計費）
    static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let home = NSHomeDirectory()
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", env["PATH"] ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ":")
        for k in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY", "CLAUDECODE"] {
            env[k] = nil
        }
        return env
    }

    // MARK: - 讀回答

    static func parse(_ p: AIProvider, output: Data, errors: Data, code: Int32, needsImage: Bool) throws -> AIReply {
        let events = output.split(separator: 0x0A).compactMap { AIJSON.dictionary(Data($0)) }
        var usage = AIUsage()
        var answer: Any?
        var text = ""
        var failure: String?
        var sawImage = p != .gemini
        var model: String?
        /// 程式出錯時自己補的訊息，模型寫成「<synthetic>」
        func note(_ any: Any?) { if let m = any as? String, !m.isEmpty, !m.hasPrefix("<") { model = m } }
        func int(_ d: [String: Any], _ k: String) -> Int { (d[k] as? NSNumber)?.intValue ?? 0 }

        for e in events {
            switch p {
            case .claude:
                if e["type"] as? String == "system", e["subtype"] as? String == "api_retry", let why = e["error"] as? String { failure = why }
                if e["type"] as? String == "system", e["subtype"] as? String == "init" { note(e["model"]) }
                if e["type"] as? String == "assistant" { note((e["message"] as? [String: Any])?["model"]) }
                guard e["type"] as? String == "result" else { continue }
                failure = nil
                text = e["result"] as? String ?? ""
                answer = e["structured_output"]
                if e["is_error"] as? Bool ?? false || e["subtype"] as? String != "success" {
                    let list = (e["errors"] as? [String])?.joined(separator: " ") ?? ""
                    failure = [text, list].first { !$0.isEmpty } ?? (e["subtype"] as? String ?? "error")
                }
                if let u = e["usage"] as? [String: Any] {
                    usage = AIUsage(input: int(u, "input_tokens") + int(u, "cache_creation_input_tokens") + int(u, "cache_read_input_tokens"),
                                    output: int(u, "output_tokens"))
                }
            case .chatgpt:
                let item = e["item"] as? [String: Any]
                note(e["model"])
                switch e["type"] as? String {
                case "item.completed" where item?["type"] as? String == "agent_message":
                    text = item?["text"] as? String ?? text
                case "turn.completed":
                    failure = nil
                    if let u = e["usage"] as? [String: Any] { usage = usage + AIUsage(input: int(u, "input_tokens"), output: int(u, "output_tokens")) }
                case "turn.failed":
                    failure = (e["error"] as? [String: Any])?["message"] as? String ?? "turn failed"
                case "error":
                    failure = e["message"] as? String ?? failure
                default: break
                }
            case .gemini:
                note(e["model"] ?? (e["result"] as? [String: Any])?["model"])
                switch e["event"] as? String {
                case "step_update":
                    let step = e["step_update"] as? [String: Any]
                    if step?["tool_name"] as? String == "read_file", step?["state"] as? String == "DONE" { sawImage = true }
                case "result":
                    guard let r = e["result"] as? [String: Any] else { continue }
                    text = r["response"] as? String ?? ""
                    answer = r["structured_output"]
                    if let s = r["status"] as? String, s != "SUCCESS" { failure = r["error"] as? String ?? s }
                    if let u = r["usage"] as? [String: Any] {
                        usage = AIUsage(input: int(u, "input_tokens"), output: int(u, "output_tokens") + int(u, "thinking_tokens"))
                    }
                case "error":
                    failure = e["message"] as? String ?? e["error"] as? String ?? "error"
                default: break
                }
            case .local: break
            }
        }
        if let failure { throw AIError.classify(p, failure) }
        if let answer, let d = try? JSONSerialization.data(withJSONObject: answer), needsImage == false || sawImage { return AIReply(json: d, usage: usage, model: model) }
        if let d = AIJSON.object(in: text), needsImage == false || sawImage { return AIReply(json: d, usage: usage, model: model) }
        if events.isEmpty || code != 0 {
            // 沒有正常開始：訊息在錯誤輸出，或直接印在輸出
            let said = [errors, output].map { String(decoding: $0.suffix(3000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            throw AIError.classify(p, said.first { !$0.isEmpty } ?? "結束代碼 \(code)")
        }
        throw AIError.badAnswer(p)
    }
}

/// 發問時用的暫存資料夾
public enum AIFolder {
    private static let lock = NSLock()
    private static var live: Set<URL> = []
    private static let prefix = "Inkback-AI-"

    static func make() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lock.lock(); live.insert(folder); lock.unlock()
        return folder
    }

    static func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
        lock.lock(); live.remove(folder); lock.unlock()
    }

    /// App 要關掉了：不等發問結束，先把還在用的都刪掉
    public static func removeAll() {
        lock.lock(); let all = live; lock.unlock()
        all.forEach(remove)
    }

    /// 上次當掉時留下來的（一天以前的）
    public static func removeOld() {
        let fm = FileManager.default
        for u in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where u.lastPathComponent.hasPrefix(prefix) {
            let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if date < Date().addingTimeInterval(-86400) { try? fm.removeItem(at: u) }
        }
    }
}

/// 執行一個程式直到結束。輸入輸出都走檔案，不會因為管線塞滿而卡住。
final class ProgramRun: @unchecked Sendable {
    struct Result {
        var code: Int32
        var output: Data
        var errors: Data
        var timedOut: Bool
    }

    private let process = Process()
    private let files: URL
    private let input: Data
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var started = false, stopping = false

    init(program: URL, arguments: [String], input: Data, work: URL, files: URL) {
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = work
        process.environment = CommandLineAI.environment()
        self.files = files
        self.input = input
    }

    func wait(timeout: TimeInterval) throws -> Result {
        let stdin = files.appendingPathComponent("in"), stdout = files.appendingPathComponent("out"), stderr = files.appendingPathComponent("err")
        try input.write(to: stdin)
        for u in [stdout, stderr] { try Data().write(to: u) }
        let handles = [try FileHandle(forReadingFrom: stdin), try FileHandle(forWritingTo: stdout), try FileHandle(forWritingTo: stderr)]
        defer { handles.forEach { try? $0.close() } }
        process.standardInput = handles[0]
        process.standardOutput = handles[1]
        process.standardError = handles[2]
        process.terminationHandler = { [done] _ in done.signal() }
        lock.lock()
        if stopping { lock.unlock(); return Result(code: -1, output: Data(), errors: Data(), timedOut: false) }
        do { try process.run() } catch { lock.unlock(); throw error }
        started = true
        lock.unlock()
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            stop()
            done.wait()
        }
        return Result(code: process.terminationStatus, output: (try? Data(contentsOf: stdout)) ?? Data(),
                      errors: (try? Data(contentsOf: stderr)) ?? Data(), timedOut: timedOut)
    }

    /// 先請它結束，三秒後還在就強制結束
    func stop() {
        lock.lock()
        stopping = true
        let alive = started && process.isRunning
        lock.unlock()
        guard alive else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}
