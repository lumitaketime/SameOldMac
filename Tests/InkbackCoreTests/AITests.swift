import XCTest
@testable import InkbackCore

/// 三家命令列程式與本機伺服器：參數、讀回答、錯誤分類。
/// 回答的樣本取自 Claude Code 2.1.357、Codex 0.180.0、Antigravity CLI 1.6.3 對假伺服器的真實輸出。
final class AIConnectionTests: XCTestCase {
    private let answer = #"{"lines":["子曰學而時習之"]}"#
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func request(image: Bool = true) -> AIRequest {
        AIRequest(system: "規則", prompt: "抄錄", image: image ? Data([0xFF, 0xD8, 0xFF]) : nil, schema: AIPrompts.scanSchema, timeout: 20)
    }

    func testClaudeArguments() throws {
        let c = try CommandLineAI.invocation(AIChoice(provider: .claude, model: "opus", effort: "medium"), request(), work: folder)
        func value(_ flag: String) -> String? { c.arguments.firstIndex(of: flag).map { c.arguments[$0 + 1] } }
        XCTAssertEqual(value("--model"), "opus")
        XCTAssertEqual(value("--effort"), "medium")
        XCTAssertEqual(value("--tools"), "")
        XCTAssertEqual(value("--setting-sources"), "")
        XCTAssertEqual(value("--system-prompt"), "規則")
        XCTAssertTrue(c.arguments.contains("--no-session-persistence"))
        let line = try XCTUnwrap(AIJSON.dictionary(c.input))
        let content = try XCTUnwrap((line["message"] as? [String: Any])?["content"] as? [[String: Any]])
        XCTAssertEqual(content.map { $0["type"] as? String }, ["image", "text"])
        XCTAssertEqual((content[0]["source"] as? [String: Any])?["data"] as? String, "/9j/")
    }

    func testCodexArguments() throws {
        let c = try CommandLineAI.invocation(AIChoice(provider: .chatgpt, model: "gpt-x", effort: "low"), request(), work: folder)
        XCTAssertEqual(c.arguments.first, "exec")
        XCTAssertEqual(c.arguments.last, "-")
        let i = try XCTUnwrap(c.arguments.firstIndex(of: "-i"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: c.arguments[i + 1]))
        XCTAssertTrue(c.arguments[i + 2].hasPrefix("-"), "-i 後面一定要接另一個參數，不然會把後面的字當成圖檔")
        XCTAssertTrue(c.arguments.contains("read-only"))
        XCTAssertTrue(c.arguments.contains(#"model_reasoning_effort="low""#))
        XCTAssertEqual(String(decoding: c.input, as: UTF8.self), "規則\n\n抄錄")
        let plain = try CommandLineAI.invocation(AIChoice(provider: .chatgpt), request(image: false), work: folder)
        XCTAssertFalse(plain.arguments.contains("-i") || plain.arguments.contains("-m"))
    }

    func testGeminiArguments() throws {
        let c = try CommandLineAI.invocation(AIChoice(provider: .gemini, model: "gemini-x-medium"), request(), work: folder)
        let prompt = c.arguments[1]
        XCTAssertTrue(prompt.contains(folder.appendingPathComponent("page.jpg").path))
        XCTAssertTrue(prompt.contains("規則"))
        let s = try XCTUnwrap(c.arguments.firstIndex(of: "--settings").flatMap { AIJSON.dictionary(Data(c.arguments[$0 + 1].utf8)) })
        let p = try XCTUnwrap(s["permissions"] as? [String: [String]])
        XCTAssertEqual(p["allow"], ["read_file(\(folder.path))"])
        XCTAssertEqual(p["deny"], ["command(*)", "write_file(*)"])
    }

    func testEnvironmentDropsKeys() {
        let e = CommandLineAI.environment(["ANTHROPIC_API_KEY": "x", "OPENAI_API_KEY": "x", "GEMINI_API_KEY": "x", "LANG": "zh", "PATH": "/x"])
        XCTAssertEqual(e["LANG"], "zh")
        XCTAssertTrue(e["PATH"]!.contains("/opt/homebrew/bin") && e["PATH"]!.hasSuffix("/x"))
        XCTAssertNil(e["ANTHROPIC_API_KEY"] ?? e["OPENAI_API_KEY"] ?? e["GEMINI_API_KEY"])
    }

    private func parse(_ p: AIProvider, _ out: String, _ err: String = "", code: Int32 = 0, image: Bool = true) throws -> AIReply {
        try CommandLineAI.parse(p, output: Data(out.utf8), errors: Data(err.utf8), code: code, needsImage: image)
    }

    func testReadAnswers() throws {
        let claude = """
        {"type":"system","subtype":"init","tools":["StructuredOutput"],"model":"x"}
        {"type":"assistant","message":{"content":[{"type":"tool_use","name":"StructuredOutput","input":{"lines":["子曰學而時習之"]}}]}}
        {"type":"result","subtype":"success","is_error":false,"num_turns":2,"result":"{\\"lines\\":[\\"子曰學而時習之\\"]}","structured_output":{"lines":["子曰學而時習之"]},"usage":{"input_tokens":10,"cache_creation_input_tokens":5,"cache_read_input_tokens":2,"output_tokens":12}}
        """
        let codex = """
        {"type":"thread.started","thread_id":"t"}
        {"type":"error","message":"Reconnecting... 1/5"}
        {"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"{\\"lines\\": [\\"子曰學而時習之\\"]}"}}
        {"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":9,"reasoning_output_tokens":0}}
        """
        let step = #"{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"read_file"}}"#
        let gemini = #"{"event":"result","result":{"status":"SUCCESS","response":"x","structured_output":{"lines":["子曰學而時習之"]},"usage":{"input_tokens":100,"output_tokens":18,"thinking_tokens":2,"total_tokens":118}}}"#
        for (p, text, usage) in [(AIProvider.claude, claude, AIUsage(input: 17, output: 12)), (.chatgpt, codex, AIUsage(input: 100, output: 9)),
                                 (.gemini, step + "\n" + gemini, AIUsage(input: 100, output: 20))] {
            let r = try parse(p, text)
            XCTAssertEqual(AIJSON.dictionary(r.json)?["lines"] as? [String], ["子曰學而時習之"])
            XCTAssertEqual(r.usage, usage)
        }
        // Gemini 沒有真的打開圖片就回答：不能相信
        XCTAssertThrowsError(try parse(.gemini, gemini)) { XCTAssertEqual($0 as? AIError, .badAnswer(.gemini)) }
        XCTAssertNoThrow(try parse(.gemini, gemini, image: false))
    }

    func testErrors() {
        func error(_ p: AIProvider, _ out: String, _ err: String = "", code: Int32 = 1) -> AIError? {
            do { _ = try parse(p, out, err, code: code); return nil } catch { return error as? AIError }
        }
        func claude(_ s: String) -> AIError? { error(.claude, #"{"type":"result","subtype":"success","is_error":true,"result":"\#(s)"}"#) }
        XCTAssertEqual(claude("Not logged in · Please run /login"), .signedOut(.claude))
        if case .limit(.claude, _)? = claude("You've hit your session limit · resets 3pm") {} else { XCTFail() }
        if case .modelRefused? = claude("There's an issue with the selected model (x). It may not exist or you may not have access to it.") {} else { XCTFail() }
        if case .limit? = error(.chatgpt, #"{"type":"turn.failed","error":{"message":"You've hit your usage limit. Try again at 5pm."}}"#) {} else { XCTFail() }
        XCTAssertEqual(error(.chatgpt, #"{"type":"turn.failed","error":{"message":"unexpected status 401 Unauthorized"}}"#), .signedOut(.chatgpt))
        XCTAssertEqual(error(.gemini, #"{"event":"result","result":{"status":"ERROR","response":"","error":"authentication failed or timed out"}}"#), .signedOut(.gemini))
        XCTAssertEqual(error(.gemini, "", "Error: flags provided but not defined: -json-schema"), .outdated(.gemini))
        XCTAssertEqual(error(.claude, "", "error: unknown option '--json-schema'"), .outdated(.claude))
        XCTAssertEqual(error(.chatgpt, #"{"type":"error","message":"Reconnecting... waiting for network (Connection failed: error sending request)"}"#), .network(.chatgpt))
        XCTAssertEqual(error(.claude, "", ""), .failed(.claude, "結束代碼 1"))
        for e in [AIError.notInstalled(.gemini), .signedOut(.claude), .limit(.chatgpt, "x"), .localNotRunning, .badAnswer(.local)] { XCTAssertFalse(e.localizedDescription.isEmpty) }
    }

    func testSettingsKeepOthers() throws {
        let u = folder.appendingPathComponent("settings.json")
        XCTAssertEqual(AISettings.load(u), AISettings())
        try Data(#"{"reader":{"fontSize":20},"ai":{"scan":null,"proof":{"provider":"claude"},"local_server":"http://x:1"}}"#.utf8).write(to: u)
        var s = AISettings.load(u)
        XCTAssertEqual(s.plan.proof?.provider, .claude)
        XCTAssertNil(s.plan.scan)
        XCTAssertEqual(s.localServer, "http://x:1")
        s.plan = AIPlan(scan: AIChoice(provider: .gemini, model: "g"))
        s.translate = AIChoice(provider: .claude, model: "opus")
        try s.save(to: u)
        XCTAssertEqual(AISettings.load(u), s)
        let root = try XCTUnwrap(AIJSON.dictionary(Data(contentsOf: u)))
        XCTAssertEqual((root["reader"] as? [String: Any])?["fontSize"] as? Int, 20)
    }

    func testOldAliasesBecomeVersions() throws {
        let u = folder.appendingPathComponent("settings.json")
        try Data(#"{"ai":{"proof":{"provider":"claude","model":"sonnet"},"scan":{"provider":"chatgpt","model":"gpt-5.3-codex"},"note":"保留"}}"#.utf8).write(to: u)
        let s = AISettings.load(u)
        XCTAssertEqual(s.plan.proof?.label, "Claude Sonnet 5.6")
        XCTAssertEqual(s.plan.scan?.label, "GPT-5.3 Codex")
        try s.save(to: u)
        XCTAssertEqual((AIJSON.dictionary(try Data(contentsOf: u))?["ai"] as? [String: Any])?["note"] as? String, "保留")
    }

    func testModelNames() {
        for (id, name) in [("claude-opus-5-6", "Claude Opus 5.6"), ("claude-haiku-4-5-20251001", "Claude Haiku 4.5"), ("claude-opus-5-6[1m]", "Claude Opus 5.6")] {
            XCTAssertEqual(AIModelNames.name(id, .claude), name)
        }
        XCTAssertEqual(AIModelNames.name("gemini-3.5-pro-high", .gemini), "Gemini 3.5 Pro High")
        XCTAssertEqual(AIModelNames.name("", .chatgpt), "ChatGPT 預設模型")
        XCTAssertEqual(AIChoice(provider: .local, model: "qwen/qwen3-8b").label, "qwen3-8b（本機）")
        // 選別名：問過一次之後，知道實際是哪一版
        AIModelNames.forgetAll()
        XCTAssertEqual(AIChoice(provider: .claude, model: "opus").label, "Claude Opus（最新版）")
        AIModelNames.remember(.claude, asked: "opus", real: "claude-opus-5-6")
        XCTAssertEqual(AIChoice(provider: .claude, model: "opus").label, "Claude Opus 5.6")
        AIModelNames.forgetAll()
    }

    // MARK: - 真的執行一支程式

    private func script(_ body: String) throws -> URL {
        let u = folder.appendingPathComponent("fake-cli")
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: u)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        return u
    }

    func testRunsProgramAndCleansUp() throws {
        // 記下工作資料夾，確認收得到問題、用完會刪掉
        let u = try script("""
        pwd > "\(folder.path)/where"
        cat > "\(folder.path)/asked"
        echo '{"type":"result","subtype":"success","is_error":false,"structured_output":{"lines":[]},"usage":{"input_tokens":1,"output_tokens":1}}'
        """)
        let ai = CommandLineAI(choice: AIChoice(provider: .claude), program: u)
        XCTAssertEqual(try ai.ask(request()).usage.total, 2)
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("asked"), encoding: .utf8).contains("抄錄"))
        let place = try String(contentsOf: folder.appendingPathComponent("where"), encoding: .utf8).trimmingCharacters(in: .newlines)
        XCTAssertTrue(place.contains("Inkback-AI-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: place))
    }

    func testTimeoutAndCancel() throws {
        let u = try script("exec sleep 30")
        var r = request()
        r.timeout = 0.5
        let t0 = Date()
        XCTAssertThrowsError(try CommandLineAI(choice: AIChoice(provider: .chatgpt), program: u).ask(r)) { XCTAssertEqual($0 as? AIError, .timedOut(.chatgpt)) }
        let ai = CommandLineAI(choice: AIChoice(provider: .claude), program: u)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { ai.cancel() }
        XCTAssertThrowsError(try ai.ask(request())) { XCTAssertEqual($0 as? AIError, .cancelled) }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 12)
    }

    // MARK: - 本機模型

    func testLocalBodyAndAnswer() throws {
        let b = try XCTUnwrap(AIJSON.dictionary(LocalAI.body(model: "qwen", request(), structured: true)))
        XCTAssertEqual(b["temperature"] as? Int, 0)
        XCTAssertEqual((b["response_format"] as? [String: Any])?["type"] as? String, "json_schema")
        let user = (b["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]]
        XCTAssertEqual((user?.first?["image_url"] as? [String: String])?["url"], "data:image/jpeg;base64,/9j/")
        XCTAssertNil(AIJSON.dictionary(try LocalAI.body(model: "qwen", request(), structured: false))?["response_format"])

        func reply(_ content: String) throws -> AIReply {
            let d = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]], "usage": ["prompt_tokens": 7, "completion_tokens": 3]])
            return try LocalAI.parse(d, status: 200, model: "qwen", hasImage: true)
        }
        for text in [answer, "<think>先看 {圖}</think>\n" + answer, "好的：\n```json\n\(answer)\n```"] {
            let r = try reply(text)
            XCTAssertEqual(AIJSON.dictionary(r.json)?["lines"] as? [String], ["子曰學而時習之"])
            XCTAssertEqual(r.usage.total, 10)
        }
        XCTAssertThrowsError(try reply("我不會")) { XCTAssertEqual($0 as? AIError, .badAnswer(.local)) }
        let no = Data(#"{"error":"Model does not support images. Please use a model that does."}"#.utf8)
        XCTAssertThrowsError(try LocalAI.parse(no, status: 400, model: "a/b", hasImage: true)) { XCTAssertEqual($0 as? AIError, .cannotSee("b")) }
    }

    func testModelLists() {
        let lm = LocalAI.options(lmStudio: [["id": "embed", "type": "embeddings"], ["id": "a/text", "type": "llm", "state": "not-loaded"],
                                            ["id": "b/see", "type": "vlm", "state": "loaded"]])
        XCTAssertEqual(lm.map(\.id), ["b/see", "a/text"])
        XCTAssertEqual(lm.map(\.seesImages), [true, false])
        let codex = AIPrograms.codexModels(Data(#"{"models":[{"slug":"b","display_name":"B","priority":2,"visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"ultra"}],"input_modalities":["text"]},{"slug":"h","visibility":"hide"},{"slug":"a","display_name":"A","priority":1}]}"#.utf8))
        XCTAssertEqual(codex.map(\.id), ["", "a", "b"])
        XCTAssertEqual(codex[2].efforts, ["low"])
        XCTAssertFalse(codex[2].seesImages)
        let gemini = AIPrograms.geminiModels("Fetching available models...\ngemini-4-neon-medium\tGemini 4 Neon (Medium)\ngemini-4-carbon-low\tGemini 4 Carbon (Low)\n")
        XCTAssertEqual(gemini.map(\.name), ["預設", "Gemini 4 Neon (Medium)", "Gemini 4 Carbon (Low)"])
        XCTAssertTrue(AIPrograms.geminiModels("Fetching available models...\nError: Please sign in to view available models.").isEmpty)
    }

    func testChoices() throws {
        XCTAssertEqual(AIChoice(argument: "claude:sonnet")?.model, "sonnet")
        XCTAssertEqual(AIChoice(argument: "local:qwen/qwen3:8b")?.model, "qwen/qwen3:8b")
        XCTAssertNil(AIChoice(argument: "someone"))
        // 舊的 book.json 沒有 ai
        let old = Data(#"{"title":"書","author":"","direction":"auto","layout":"auto"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(MakeOptions.self, from: old).ai)
        let some = Data(#"{"provider":"claude"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(AIChoice.self, from: some), AIChoice(provider: .claude))
    }
}

/// 大模型的回答怎麼變成修改（SPEC 第 9 節的硬規則）
final class AIReviewTests: XCTestCase {
    private func line(_ text: String, _ i: Int = 0, others: [String] = [], page: Int = 1) -> ScanLine {
        ScanLine(page: page, block: 0, line: i, orientation: .horizontal, bbox: [0.1, 0.1 + 0.05 * Double(i), 0.8, 0.04], engine: "vision",
                 candidates: ([text] + others).map { .init(text: $0, confidence: others.isEmpty ? 0.9 : 0.4) })
    }

    private func page(_ lines: [ScanLine], number: Int = 1) -> ScanPage {
        ScanPage(page: number, width: 1000, height: 1400, kind: .text, orientation: .horizontal, charSize: 24, lines: lines, pictures: [], seconds: 0)
    }

    private func scan(_ old: String, _ new: String, sure: Bool = true) -> [Patch] {
        let s = AIScanPage(page: 1, choice: AIChoice(provider: .claude, model: "claude-opus-5-6"), lines: [.init(block: 0, line: 0, text: new, sure: sure)], usage: AIUsage())
        return AIReviewRules.patches(s, page([line(old)]))
    }

    func testDifferences() {
        func d(_ a: String, _ b: String) -> [String] {
            let x = Array(a), y = Array(b)
            return TextCompare.differences(x, y).map { "\(String(x[$0.a]))→\(String(y[$0.b]))" }
        }
        XCTAssertEqual(d("他己經走了", "他已經走了"), ["己→已"])
        XCTAssertEqual(d("子日「學", "子曰：「學"), ["日→曰："])
        XCTAssertEqual(d("甲乙丙丁戊", "甲丙丁己戊"), ["乙→", "→己"])
        XCTAssertEqual(d("好,是嗎?", "好，是嗎？"), [])
        XCTAssertEqual(d("", "字"), ["→字"])
    }

    func testScanTurnsIntoPatches() {
        let p = scan("他己經離開了，間他也沒用", "他已經離開了，問他也沒用。")
        XCTAssertEqual(p.map(\.status), [.auto, .auto, .auto])
        XCTAssertEqual(Patch.apply(p, to: "他己經離開了，間他也沒用"), "他已經離開了，問他也沒用。")
        XCTAssertEqual(p[0].source, .vlm)
        XCTAssertEqual(p[0].model, "Claude Opus 5.6")
        // 只差空白、全半形：不算
        XCTAssertTrue(scan("第一章　為政", "第一章 為政").isEmpty)
        XCTAssertTrue(scan("好,走吧", "好，走吧").isEmpty)
        // 有空白的行，位置要對
        XCTAssertEqual(Patch.apply(scan("第 二 章　為攻", "第二章　為政"), to: "第 二 章　為攻"), "第 二 章　為政")
    }

    func testScanIsCareful() {
        XCTAssertEqual(scan("他己經離開了", "他已經離開了", sure: false).map(\.status), [.pending])
        // 差太多：整行當建議
        XCTAssertEqual(scan("甲乙丙丁戊", "完全不同的一行字").map(\.status), [.pending])
        XCTAssertEqual(scan("污點", "").map(\.after), [""])
        // 簡繁、異體不自動改
        XCTAssertEqual(scan("裡面有學問在", "里面有学問在").map(\.status), [.pending, .pending])
        // 對錯行：丟掉
        let s = AIScanPage(page: 1, choice: AIChoice(provider: .claude), lines: [.init(block: 0, line: 0, text: "有朋自遠方來", sure: true),
                                                                               .init(block: 0, line: 1, text: "有朋自遠方來", sure: true)], usage: AIUsage())
        XCTAssertTrue(AIReviewRules.patches(s, page([line("學而時習之", 0), line("有朋自遠方來", 1)])).isEmpty)
    }

    func testLocate() throws {
        let plain = Patch.applied([], to: "間他也間不出來，己經晚了")
        XCTAssertNil(AIReviewRules.locate("間", "問", in: plain), "出現兩次，不知道是哪一個")
        let a = try XCTUnwrap(AIReviewRules.locate("也間不", "也問不", in: plain))
        XCTAssertEqual([a.start, a.end], [3, 4])
        XCTAssertEqual(a.after, "問")
        XCTAssertNil(AIReviewRules.locate("沒有的字", "有的字", in: plain))
        // 前面的修改改變了字數，位置仍然要對回原始文字；改過的字不能再改
        let rule = Patch(id: "r", page: 1, block: 0, line: 0, charStart: 1, charEnd: 2, before: "日", after: "曰：", source: .rule, status: .auto)
        let changed = Patch.applied([rule], to: "子日「末之能行」")
        XCTAssertEqual(String(changed.map(\.character)), "子曰：「末之能行」")
        XCTAssertEqual(AIReviewRules.locate("末", "未", in: changed)?.start, 3)
        XCTAssertNil(AIReviewRules.locate("曰", "日", in: changed))
    }

    func testProofRules() {
        let l = line("他己經末到了", others: ["他已經末到了"])
        func result(_ start: Int, _ before: String, _ after: String, sure: Bool = true) -> Patch.Status? {
            let s = AIProofPage(page: 1, choice: AIChoice(provider: .gemini), fixes: [.init(block: 0, line: 0, start: start, end: start + before.count, before: before, after: after, reason: "", sure: sure)], usage: AIUsage())
            return AIReviewRules.patches(s, page([l])) { a, b in Set([a, b]) == Set("末未") ? 0.9 : 0.1 }.first?.status
        }
        XCTAssertEqual(result(1, "己", "已"), .auto, "Vision 的候選")
        XCTAssertEqual(result(3, "末", "未"), .auto, "字形像")
        XCTAssertEqual(result(3, "末", "未", sure: false), .pending)
        XCTAssertEqual(result(4, "到", "來"), .pending, "字形不像")
        XCTAssertEqual(result(4, "到", "到達"), .pending, "字數變了")
        XCTAssertNil(result(1, "己經末到", "很早以前就已經沒到"), "改寫")
        XCTAssertNil(result(2, "經", "经"), "簡繁轉換")
        XCTAssertNil(result(2, "己", "已"), "位置和原文對不上")
    }

    // MARK: - 整個流程

    private struct Pages: PageSource {
        let pageCount: Int
        func grayImage(page: Int) throws -> GrayImage { GrayImage(width: 1, height: 1, pixels: [255]) }
        func jpeg(page: Int, rect: [Double], maxDimension: Int) -> Data? { Data([UInt8(page)]) }
    }

    /// 假的大模型：看圖時照答案回答，糾錯時把「末」改成「未」
    private final class FakeAI: AIService, @unchecked Sendable {
        let choice = AIChoice(provider: .claude, model: "opus")
        let parallel = 2
        /// 程式回報的實際模型
        let real = "claude-opus-5-6"
        var truth: [Int: [String]] = [:]
        var failAfter = Int.max
        var failure = AIError.limit(.claude, "")
        private(set) var asked: [AIRequest] = []
        private let lock = NSLock()

        func ask(_ r: AIRequest) throws -> AIReply {
            lock.lock()
            asked.append(r)
            let n = asked.count
            lock.unlock()
            if n > failAfter { throw failure }
            let json: [String: Any]
            if let image = r.image {
                json = ["lines": truth[Int(image[0])]!.enumerated().map { ["id": $0.offset + 1, "text": $0.element, "sure": true] as [String: Any] }]
            } else {
                let lines = r.prompt.components(separatedBy: "文字：\n").last!.split(separator: "\n")
                json = ["fixes": lines.filter { $0.contains("末能") }.map { l -> [String: Any] in
                    ["id": Int(l.split(separator: "\t")[0])!, "before": "末", "after": "未", "reason": "形近", "sure": true]
                }]
            }
            return AIReply(json: try JSONSerialization.data(withJSONObject: json), usage: AIUsage(input: 100, output: 10), model: real)
        }

        func cancel() {}
    }

    private func project(_ texts: [[String]]) throws -> (MakeProject, MakeProject.Info) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let p = MakeProject(root: root)
        for (i, t) in texts.enumerated() { try p.savePage(page(t.enumerated().map { line($0.element, $0.offset, page: i + 1) }, number: i + 1)) }
        let info = MakeProject.Info(id: "t", sourceName: "t.pdf", pageCount: texts.count, options: MakeOptions(title: "測試"))
        return (p, info)
    }

    private let raw = [["他己經走了，我末能送他。", "這一行是對的，不用改。"], ["苟子說過這句話，大家都知道。", "今天天氣很好，我們出去走走。"]]

    func testScanThenProof() throws {
        let (p, info) = try project(raw)
        let ai = FakeAI()
        ai.truth = [1: ["他已經走了，我末能送他。", "這一行是對的，不用改。"], 2: ["荀子說過這句話，大家都知道。", "今天天氣很好，我們出去走走。"]]
        let reviewer = AIReviewer(project: p, source: Pages(pageCount: 2), service: ai)
        XCTAssertNil(try reviewer.run(.scan, info: info) { _, _ in }.error)
        XCTAssertNil(try reviewer.run(.proof, info: info) { _, _ in }.error)
        XCTAssertEqual(ai.asked.count, 3, "看圖一頁一題；糾錯兩頁合成一批")
        XCTAssertTrue(ai.asked[2].prompt.contains("他已經走了"), "糾錯要用看圖核對改好的文字")
        XCTAssertNil(ai.asked[2].image)
        let maker = BookMaker(project: p, source: Pages(pageCount: 2), recognizer: MakerTests.Fake())
        try maker.export(info: info)
        let text = try String(contentsOf: p.text, encoding: .utf8)
        XCTAssertTrue(text.contains("他已經走了"))
        XCTAssertTrue(text.contains("荀子說過這句話"))
        let sum = p.aiSummary(info)
        XCTAssertEqual(sum.usage.total, 330)
        XCTAssertEqual(sum.applied + sum.pending, 2, "「己經」規則已經改好了，不重複算在 AI 頭上")
        // 再跑一次：不會重問
        _ = try reviewer.run(.scan, info: info) { _, _ in }
        _ = try reviewer.run(.proof, info: info) { _, _ in }
        XCTAssertEqual(ai.asked.count, 3)
        // 使用者退回的，重新輸出也不會再套用；採用的會保留
        let fix = try XCTUnwrap(p.loadPatches().first { $0.after == "荀" })
        try decide(p, fix, .rejected)
        if let m = p.loadPatches().first(where: { $0.source == .model }) { try decide(p, m, .human) }
        try maker.export(info: info)
        let again = try String(contentsOf: p.text, encoding: .utf8)
        XCTAssertTrue(again.contains("苟子說過") && again.contains("我未能送他"))
        XCTAssertEqual(Set(p.loadPatches().map(\.key)).count, p.loadPatches().count, "同一處修改只能有一筆")
        XCTAssertEqual(p.aiMessage(info), "Claude Opus 5.6 改了 1 處（用了 330 token）")
    }

    private func decide(_ p: MakeProject, _ patch: Patch, _ status: Patch.Status) throws {
        try p.savePatches(p.loadPatches().map { q in
            var q = q
            if q.key == patch.key { q.status = status }
            return q
        })
    }

    func testStopsAtLimitAndContinues() throws {
        let many = (0 ..< 6).map { _ in raw[0] }
        let (p, info) = try project(many)
        let ai = FakeAI()
        for i in 1 ... 6 { ai.truth[i] = ["他已經走了，我末能送他。", "這一行是對的，不用改。"] }
        ai.failAfter = 3
        let first = AIReviewer(project: p, source: Pages(pageCount: 6), service: ai)
        let stopped = try first.run(.scan, info: info) { _, _ in }
        XCTAssertEqual(stopped.error, .limit(.claude, ""))
        XCTAssertTrue(stopped.problem(.scan)?.hasPrefix("看圖核對做到 3／6 頁停下來") ?? false)
        XCTAssertEqual(p.finishedAI(.scan, info), 3)
        ai.failAfter = .max
        XCTAssertNil(try AIReviewer(project: p, source: Pages(pageCount: 6), service: ai).run(.scan, info: info) { _, _ in }.error)
        XCTAssertEqual(p.finishedAI(.scan, info), 6)
        p.resetAI(.scan)
        XCTAssertEqual(p.finishedAI(.scan, info), 0)
        // 一直答錯：重試之後放棄，不會當成功
        ai.failAfter = 0
        ai.failure = .badAnswer(.claude)
        let bad = AIReviewer(project: p, source: Pages(pageCount: 6), service: ai)
        bad.retryDelays = [0]
        XCTAssertEqual(try bad.run(.scan, info: info) { _, _ in }.error, .badAnswer(.claude))
        bad.cancel()
        XCTAssertThrowsError(try bad.run(.scan, info: info) { _, _ in })
    }

    func testHumanLinesAreLocked() throws {
        let (p, info) = try project([raw[0]])
        try p.setHumanText("他己經走了，我末能送他！", for: try XCTUnwrap(p.loadPage(1)).lines[0])
        let ai = FakeAI()
        _ = try AIReviewer(project: p, source: Pages(pageCount: 1), service: ai).run(.proof, info: info) { _, _ in }
        let page = try XCTUnwrap(p.loadPage(1))
        XCTAssertEqual(MakeProject.apply(p.currentPatches([page]), to: page).lines[0].text, "他己經走了，我末能送他！")
    }

    func testGlyphSimilarityOnMac() throws {
        guard let same = GlyphSimilarity.score("己", "已") else { return }      // 沒有系統字型的機器不測
        XCTAssertGreaterThan(same, GlyphSimilarity.threshold)
        for (a, b) in [("末", "未"), ("大", "太"), ("間", "問"), ("日", "曰"), ("苟", "荀"), ("戌", "戍")] {
            XCTAssertGreaterThan(GlyphSimilarity.score(Character(a), Character(b)) ?? 0, GlyphSimilarity.threshold, a + b)
        }
        for (a, b) in [("他", "我"), ("天", "地"), ("的", "了"), ("因", "為"), ("君", "子")] {
            XCTAssertLessThan(GlyphSimilarity.score(Character(a), Character(b)) ?? 1, GlyphSimilarity.threshold, a + b)
        }
    }
}
