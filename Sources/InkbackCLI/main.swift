import Foundation
import InkbackCore

// inkback：Inkback 的命令列工具。

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? ""

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

/// 取出「--名稱 值」的值
func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

final class ResultBox<T>: @unchecked Sendable { var value: Result<T, Error>? }

/// 等一個 async 的工作做完
func wait<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = ResultBox<T>(), done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.value = .success(try await body()) } catch { box.value = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.value!.get()
}

/// App 的設定檔；命令列也用裡面的本機模型位址
let settings = AISettings.load(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Inkback/settings.json"))

/// 「--ai-scan claude:sonnet」
func aiChoice(_ name: String) -> AIChoice? {
    guard let text = option(name) else { return nil }
    guard let c = AIChoice(argument: text) else { fail("\(name) 要寫 claude、chatgpt、gemini 或 local，後面可以加「:模型名稱」", code: 64) }
    return c
}

/// 大模型看圖核對、糾錯。沒做完時回傳原因，書還是會照樣輸出。
func review(_ project: MakeProject, _ source: PageSource, _ info: MakeProject.Info) throws -> String? {
    var problem: String?
    for (stage, choice) in [(AIStage.scan, info.options.ai?.scan), (.proof, info.options.ai?.proof)] {
        guard let choice else { continue }
        let server = settings.localServer
        let service: AIService
        do { service = try wait { try await AIPrograms.service(for: choice, localServer: server) } } catch { return "\(stage.name)沒有開始：\(error.localizedDescription)" }
        let report = try AIReviewer(project: project, source: source, service: service).run(stage, info: info) { done, total in
            FileHandle.standardError.write(Data("\r\(stage.name)（\(service.choice.label)）：\(done)／\(total) 頁".utf8))
        }
        FileHandle.standardError.write(Data("\n".utf8))
        problem = report.problem(stage) ?? problem
        if report.error != nil { return problem }
    }
    return problem
}

func listAI() {
    for p in AIProvider.allCases {
        let server = settings.localServer
        let state = (try? wait { await AIPrograms.check(p, localServer: server) }) ?? .missing
        switch state {
        case .missing: print("\(p.name)：\(p == .local ? "LM Studio 或 Ollama 沒有打開" : "還沒安裝 \(p.programName)")")
        case .signedOut: print("\(p.name)：還沒登入")
        case .ready(let models, let detail):
            print("\(p.name)：可以用（\(detail)）")
            for m in models where !m.id.isEmpty { print("    \(p.rawValue):\(m.id)" + (m.note.isEmpty ? "" : "　\(m.note)")) }
        }
    }
}

func makeBook(_ pdf: URL) {
    #if canImport(Vision)
    do {
        guard let out = option("--out") else { fail("要加上 --out <資料夾>", code: 64) }
        let pages = try PDFPages(url: pdf)
        var options = MakeOptions(title: option("--title") ?? pdf.deletingPathExtension().lastPathComponent, author: option("--author") ?? "")
        options.direction = option("--direction").flatMap(MakeOptions.Direction.init(rawValue:)) ?? .auto
        options.layout = option("--layout").flatMap(MakeOptions.Direction.init(rawValue:)) ?? .auto
        if let range = option("--pages")?.split(separator: "-").compactMap({ Int($0) }), let first = range.first {
            options.firstPage = first
            options.lastPage = range.last
        }
        let plan = AIPlan(scan: aiChoice("--ai-scan"), proof: aiChoice("--ai-proof"))
        options.ai = plan.isEmpty ? nil : plan
        let project = MakeProject(root: URL(fileURLWithPath: out, isDirectory: true))
        var info = MakeProject.Info(id: pdf.deletingPathExtension().lastPathComponent, sourceName: pdf.lastPathComponent,
                                    pageCount: pages.pageCount, options: options)
        let start = Date()
        let maker = BookMaker(project: project, source: pages, recognizer: VisionRecognizer())
        if let px = option("--char-pixels").flatMap(Double.init) { maker.targetCharPixels = px }     // 測試放大倍率用
        try maker.recognize(info: &info) { done, total in
            FileHandle.standardError.write(Data("\r辨識中：\(done)／\(total) 頁".utf8))
        }
        FileHandle.standardError.write(Data("\n".utf8))
        info.aiProblem = try review(project, pages, info)
        let book = try maker.export(info: info)
        info.aiMessage = project.aiMessage(info)
        info.status = .done
        info.finished = Date()
        try project.saveInfo(info)
        print("完成：\(book.chapters.count) 章、\(book.characterCount) 字、\(book.vertical ? "直排" : "橫排")，花了 \(Int(Date().timeIntervalSince(start))) 秒")
        if let m = info.aiMessage { print(m) }
        if let p = info.aiProblem { print("注意：\(p)。再執行一次同樣的指令會從沒做完的頁接下去") }
        for u in [project.epub, project.text, project.markdown] { print(u.path) }
    } catch {
        fail("轉換失敗：\(error.localizedDescription)")
    }
    #else
    fail("文字辨識只能在 Mac 上執行")
    #endif
}

func writeSampleScans(_ dir: URL) {
    #if canImport(CoreText)
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for vertical in [false, true] {
            guard let s = SampleScan.make(vertical: vertical) else { fail("無法產生範例掃描檔") }
            let name = vertical ? "vertical" : "horizontal"
            try s.pdf.write(to: dir.appendingPathComponent("\(name).pdf"))
            try Data(s.truth.utf8).write(to: dir.appendingPathComponent("\(name).truth.txt"))
            print(dir.appendingPathComponent("\(name).pdf").path)
        }
    } catch {
        fail("寫入失敗：\(error.localizedDescription)")
    }
    #else
    fail("這個指令只能在 Mac 上執行")
    #endif
}

switch command {
case "--version", "-v", "version":
    print("inkback \(InkbackCore.version)")

case "samples":
    // inkback samples <資料夾>：產生範例 EPUB
    guard arguments.count >= 2 else { fail("用法：inkback samples <資料夾>", code: 64) }
    let dir = URL(fileURLWithPath: arguments[1])
    do {
        for url in try SampleBooks.write(to: dir) { print(url.path) }
    } catch {
        fail("產生範例書失敗：\(error.localizedDescription)")
    }

case "epub-info":
    // inkback epub-info <書.epub>：顯示 EPUB 的書目、章節與目錄
    guard arguments.count >= 2 else { fail("用法：inkback epub-info <書.epub>", code: 64) }
    do {
        let book = try EPUBParser.parse(BookFiles.openSource(URL(fileURLWithPath: arguments[1])))
        print("書名：\(book.title)")
        print("作者：\(book.author.isEmpty ? "（不詳）" : book.author)")
        print("語言：\(book.language ?? "（未標示）")")
        print("翻頁方向：\(book.isRightToLeft ? "由右往左" : "由左往右")；直排：\(book.hasVerticalWriting ? "是" : "否")")
        print("封面：\(book.coverPath ?? "（沒有）")")
        print("章節：\(book.spine.count) 個")
        for (i, item) in book.spine.enumerated() {
            print(String(format: "  %3d  ", i) + item.path + (item.linear ? "" : "（非線性）"))
        }
        print("目錄：\(book.toc.count) 項")
        for e in book.toc {
            let indent = String(repeating: "  ", count: e.level + 1)
            let target = e.spineIndex.map { "第 \($0) 章" } ?? "（不在 spine 裡）"
            print("\(indent)\(e.title)　→ \(target)\(e.fragment.map { "#\($0)" } ?? "")")
        }
    } catch {
        fail("讀取失敗：\(error.localizedDescription)")
    }

case "make":
    // inkback make <書.pdf> --out <資料夾>：掃描 PDF 轉成 EPUB、TXT、Markdown
    guard arguments.count >= 2, !arguments[1].hasPrefix("--") else { fail("用法：inkback make <書.pdf> --out <資料夾>", code: 64) }
    makeBook(URL(fileURLWithPath: arguments[1]))

case "ai":
    // inkback ai：這台 Mac 上可以用哪些大模型
    listAI()

case "sample-scan":
    // inkback sample-scan <資料夾>：產生假的掃描版 PDF 和標準答案
    guard arguments.count >= 2 else { fail("用法：inkback sample-scan <資料夾>", code: 64) }
    writeSampleScans(URL(fileURLWithPath: arguments[1]))

case "eval":
    // inkback eval <結果.txt> --truth <答案.txt>：算錯字率
    guard arguments.count >= 2, let truth = option("--truth") else { fail("用法：inkback eval <結果.txt> --truth <答案.txt>", code: 64) }
    do {
        let result = try String(contentsOfFile: arguments[1], encoding: .utf8), answer = try String(contentsOfFile: truth, encoding: .utf8)
        let words = EditDistance.characterErrorRate(truth: answer, result: result, punctuation: false)
        let all = EditDistance.characterErrorRate(truth: answer, result: result, punctuation: true)
        print(String(format: "錯字率：%.2f%%（含標點 %.2f%%）", words * 100, all * 100))
    } catch {
        fail("讀取失敗：\(error.localizedDescription)")
    }

case "", "--help", "-h", "help":
    print("""
    inkback \(InkbackCore.version)：Inkback 的命令列工具

    用法：
      inkback --version              顯示版本
      inkback samples <資料夾>        產生範例 EPUB（《論語》橫排、直排、插圖與長目錄）
      inkback epub-info <書.epub>    顯示 EPUB 的書目、章節與目錄
      inkback make <書.pdf> --out <資料夾>
                                     把掃描 PDF 轉成 EPUB、TXT、Markdown
          --title 書名  --author 作者
          --direction auto｜horizontal｜vertical   原書的文字方向，預設自動判斷
          --layout auto｜horizontal｜vertical      輸出的版式，預設照原書
          --pages 10-20                           只做這幾頁
          --ai-scan claude   --ai-proof chatgpt   用大模型看圖核對、糾錯（claude、chatgpt、gemini、local，
                                                  後面可以加「:模型名稱」；不寫就完全在本機辨識）
      inkback ai                     這台 Mac 上可以用哪些大模型
      inkback eval <結果.txt> --truth <答案.txt>
                                     和標準答案比對，算錯字率
      inkback sample-scan <資料夾>    產生測試用的假掃描 PDF 和標準答案
      inkback --help                 顯示這個說明
    """)

default:
    fail("不認得的指令：\(arguments.joined(separator: " "))\n用 inkback --help 看用法。", code: 64)
}
