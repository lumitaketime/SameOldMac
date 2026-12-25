import Foundation

/// 翻好的一本書
public struct TranslatedBook: Sendable {
    public var epub: Data
    public var title: String
    /// AI 答不好、保留原文的段數
    public var kept = 0
    /// AI 檢查改了幾處
    public var fixed = 0
    public var usage = AIUsage()
    /// 實際翻譯的模型
    public var models: [String] = []
}

/// 翻譯一本書。用到 AI 的翻譯有自己的資料夾（Translations/<id>），做好一批存一批，停下來之後可以接著做。
public final class BookTranslator: @unchecked Sendable {
    /// job.json
    public struct Info: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// 書架上原來那本書
        public var bookID: String
        public var sourceTitle: String
        public var options: TranslateOptions
        public var method: TranslateMethod
        public var created: Date
        /// 幾段
        public var done = 0
        public var total = 0
        /// 停下來的原因；nil 是還沒做完或已經做完
        public var error: String?
        /// 做完之後放上書架的那本書
        public var resultID: String?
        public var message: String?
    }

    public let folder: URL
    /// 一批大約幾個字；nil 是依模型決定
    var batchCharacters: Int?
    var retryDelays: [Double] = [2, 10]

    private let lock = NSLock()
    private var runner: AIBatchRunner?
    private var stopped = false

    public init(folder: URL) { self.folder = folder }

    // MARK: - 工作資料夾

    private var jobFile: URL { folder.appendingPathComponent("job.json") }
    private var source: URL { folder.appendingPathComponent("source.epub") }
    private var batchFolder: URL { folder.appendingPathComponent("batches") }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// 這本書是哪一種中文（或不是中文）
    public static func script(of epub: URL) throws -> ChineseConverter.Script { try ChineseConverter.script(of: TranslatableBook(url: epub).sample) }

    /// 翻成 target 要用哪一種做法；不用翻、或沒有選 AI 時丟出說明
    public static func method(_ options: TranslateOptions, from script: ChineseConverter.Script) throws -> TranslateMethod {
        if let want = options.target.script {
            if script == want { throw TranslateError.nothingToDo(options.target.name) }
            if script != .notChinese { return options.ai != nil && options.target == .traditional ? .convertAndCheck : .convert }
        }
        guard options.ai != nil else { throw TranslateError.needsAI(options.target.name) }
        return .ai
    }

    /// 建立要用 AI 的翻譯工作
    public static func create(in root: URL, epub: URL, bookID: String, title: String, options: TranslateOptions, method: TranslateMethod) throws -> (BookTranslator, Info) {
        let id = UUID().uuidString.lowercased()
        let t = BookTranslator(folder: root.appendingPathComponent(id))
        try FileManager.default.createDirectory(at: t.batchFolder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: epub, to: t.source)
        let info = Info(id: id, bookID: bookID, sourceTitle: title, options: options, method: method, created: Date())
        try t.save(info)
        return (t, info)
    }

    public func save(_ info: Info) throws { try Self.encoder.encode(info).write(to: jobFile, options: .atomic) }
    public func load() -> Info? { (try? Data(contentsOf: jobFile)).flatMap { try? Self.decoder.decode(Info.self, from: $0) } }

    // MARK: - 在這台 Mac 上轉換

    /// 簡繁互換，不用 AI
    public static func convert(epub: URL, options: TranslateOptions) throws -> TranslatedBook {
        var book = try TranslatableBook(url: epub)
        let c = options.converter
        let title = options.title.isEmpty ? c.text(book.book.title) : options.title
        book.convert(c)
        let data = try book.epub(.init(title: title, person: c.name, other: c.text, target: options.target, identifier: newIdentifier()))
        return TranslatedBook(epub: data, title: title)
    }

    private static func newIdentifier() -> String { "urn:uuid:" + UUID().uuidString.lowercased() }

    // MARK: - 用 AI

    private struct Batch: Codable {
        struct Item: Codable { var source: String; var text: String? }
        struct Name: Codable { var source: String; var target: String }
        var choice: AIChoice
        var usage: AIUsage
        var items: [Item]
        var names: [Name]
        var fixed: Int
    }

    /// 做好的結果
    private struct Results {
        var texts: [String: String] = [:]
        var kept = Set<String>()
        var names: [String: String] = [:]
        var order: [String] = []
        var usage = AIUsage()
        var models: [String] = []
        var fixed = 0
        var files = 0

        mutating func add(_ b: Batch) {
            for i in b.items {
                if let t = i.text { texts[i.source] = t; kept.remove(i.source) } else if texts[i.source] == nil { kept.insert(i.source) }
            }
            for n in b.names where names[n.source] == nil { names[n.source] = n.target; order.append(n.source) }
            usage = usage + b.usage
            fixed += b.fixed
            if !models.contains(b.choice.label) { models.append(b.choice.label) }
            files += 1
        }
    }

    private func loadResults() -> Results {
        var r = Results()
        let files = ((try? FileManager.default.contentsOfDirectory(at: batchFolder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let b = (try? Data(contentsOf: f)).flatMap({ try? Self.decoder.decode(Batch.self, from: $0) }) { r.add(b) }
        }
        return r
    }

    public func cancel() {
        lock.lock(); stopped = true; let r = runner; lock.unlock()
        r?.cancel()
    }

    /// 要請 AI 做的每一段（同樣的文字只問一次）
    private static func segments(_ book: TranslatableBook, _ info: Info) -> [String] {
        var seen = Set<String>(), out: [String] = []
        func add(_ s: String) { if !s.isEmpty, seen.insert(s).inserted { out.append(s) } }
        if info.method == .ai {
            if info.options.title.isEmpty { add(trim(book.book.title)) }
            for d in book.documents { for u in d.units { add(trim(d.markup.coded(u).text)) } }
        } else {
            let c = info.options.converter
            for d in book.documents {
                for u in d.units {
                    let old = d.markup.plain(u)
                    if ChineseConverter.isAmbiguous(String(old)) { add(String(c.characters(old))) }
                }
            }
        }
        return out
    }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 中日文一個字算 1，其他文字四個字母大約一個 token
    private static func weight(_ s: String) -> Double { s.reduce(0) { $0 + (($1.unicodeScalars.first?.value ?? 0) >= 0x2E80 ? 1 : 0.3) } }

    /// 問 AI，做到完或停下來。progress 回報（做好的段數、總段數）。只有被停止時才丟出錯誤。
    public func run(service: AIService, progress: @escaping @Sendable (Int, Int) -> Void) throws -> AIBatchReport {
        guard let info = load(), FileManager.default.fileExists(atPath: source.path) else { throw TranslateError.missingSource }
        let book = try TranslatableBook(url: source)
        let all = Self.segments(book, info)
        let state = NSLock()
        var results = loadResults()
        var next = results.files
        let position = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element, $0.offset) })
        // 上次沒翻好的，這次再試
        let todo = all.filter { results.texts[$0] == nil }
        let local = service.choice.provider == .local
        let limit = Double(batchCharacters ?? (info.method == .ai ? (local ? 700 : 2400) : (local ? 1200 : 5000)))
        var batches: [[String]] = [], size = 0.0
        for s in todo {
            let w = Self.weight(s)
            if batches.isEmpty || size + w > limit || batches[batches.count - 1].count >= 80 {
                batches.append([s]); size = w
            } else {
                batches[batches.count - 1].append(s); size += w
            }
        }

        let r = AIBatchRunner(service)
        r.retryDelays = retryDelays
        lock.lock(); runner = r; let cancelled = stopped; lock.unlock()
        if cancelled { throw MakeError.cancelled }

        func save(_ b: Batch) throws {
            state.lock()
            defer { state.unlock() }
            next += 1
            try FileManager.default.createDirectory(at: batchFolder, withIntermediateDirectories: true)
            try Self.encoder.encode(b).write(to: batchFolder.appendingPathComponent(String(format: "%05d.json", next)), options: .atomic)
            results.add(b)
        }
        let body: ([String]) throws -> Void = { batch in
            state.lock()
            let rest = batch.filter { results.texts[$0] == nil }
            let known = results.order.compactMap { n in results.names[n].map { (n, $0) } }
            state.unlock()
            guard !rest.isEmpty else { return }
            if info.method == .ai {
                let joined = rest.joined(separator: "\n")
                let names = Array(known.filter { joined.contains($0.0) }.prefix(100))
                let at = position[rest[0]] ?? 0
                let before = String(all[max(0, at - 2) ..< at].joined(separator: " ").suffix(200))
                try self.translate(rest, info, book.book.title, names, before, service, save)
            } else {
                try self.check(rest, service, save)
            }
        }
        // 第一批先單獨做，人名對照表才有內容給後面的用
        let done = all.count - todo.count
        var report = try r.run(Array(batches.prefix(1)), size: \.count, done: done, total: all.count, atOnce: 1, progress, body)
        if report.error == nil, batches.count > 1 {
            let first = report
            report = try r.run(Array(batches.dropFirst()), size: \.count, done: first.done, total: all.count, progress, body)
            report.skipped += first.skipped
        }
        return report
    }

    private struct Answer: Decodable {
        struct Item: Decodable { var id: Int; var text: String }
        struct Name: Decodable { var source: String; var target: String }
        var items: [Item]
        var names: [Name]?
    }

    private func translate(_ batch: [String], _ info: Info, _ title: String, _ names: [(String, String)], _ before: String,
                           _ service: AIService, _ save: (Batch) throws -> Void) throws {
        let target = info.options.target
        var rough: [String: String] = [:]

        /// 問一次；回傳答得好的，其他的記在 rough
        func ask(_ items: [String], again: Bool) throws -> Batch {
            let reply = try service.ask(AIRequest(system: TranslatePrompts.system(target),
                                                  prompt: TranslatePrompts.prompt(items, title: title, names: names, before: before, target: target, again: again),
                                                  schema: TranslatePrompts.schema))
            guard let a = try? JSONDecoder().decode(Answer.self, from: reply.json) else { throw AIError.badAnswer(service.choice.provider) }
            var good: [Batch.Item] = [], seen = Set<Int>()
            for i in a.items where i.id >= 1 && i.id <= items.count && seen.insert(i.id).inserted {
                let s = items[i.id - 1], t = Self.trim(i.text)
                if t.isEmpty { continue }
                if Self.marks(t) == Self.marks(s), !Self.untouched(s, t, target) { good.append(.init(source: s, text: t)) } else if t != s { rough[s] = t }
            }
            let list = (a.names ?? []).filter { !$0.source.isEmpty && !$0.target.isEmpty && $0.source.count <= 40 && $0.target.count <= 60 }
            return Batch(choice: service.choice.answered(by: reply.model), usage: reply.usage, items: good,
                         names: list.prefix(60).map { .init(source: $0.source, target: $0.target) }, fixed: 0)
        }

        let first = try ask(batch, again: false)
        // 一段都沒答對：當成答錯，由外面重試
        if first.items.isEmpty, rough.isEmpty { throw AIError.badAnswer(service.choice.provider) }
        let answered = Set(first.items.map(\.source))
        let rest = batch.filter { !answered.contains($0) }
        if !first.items.isEmpty || rest.isEmpty { try save(first) }
        guard !rest.isEmpty else { return }
        var second = try ask(rest, again: true)
        let fine = Set(second.items.map(\.source))
        // 還是對不上：記號修一修就用；完全沒有譯文的保留原文
        for s in rest where !fine.contains(s) { second.items.append(.init(source: s, text: rough[s])) }
        try save(second)
    }

    /// 文字裡的記號：<g1>、</g1>、<x2/>
    private static func marks(_ s: String) -> [String] {
        var out: [String] = [], rest = Substring(s)
        while let a = rest.firstIndex(of: "<"), let b = rest[a...].firstIndex(of: ">") {
            let m = rest[a ... b].filter { !$0.isWhitespace }
            if m.count > 3, m.contains(where: \.isNumber), "gx/".contains(m[m.index(after: m.startIndex)]) { out.append(m) }
            rest = rest[rest.index(after: b)...]
        }
        return out.sorted()
    }

    /// 原文照抄，沒有翻譯
    private static func untouched(_ s: String, _ t: String, _ target: TranslateTarget) -> Bool {
        guard s == t, s.filter(\.isLetter).count > 24 else { return false }
        let han = s.filter(ChineseConverter.isHan).count * 3 > s.filter(\.isLetter).count
        // 本來就是目標語言的段落，照抄是對的
        if target.isChinese { return !han || ChineseConverter.script(of: s) != target.script }
        return target == .english ? han : true
    }

    private struct Fixes: Decodable {
        struct Fix: Decodable { var id: Int; var before: String; var after: String }
        var fixes: [Fix]
    }

    private func check(_ batch: [String], _ service: AIService, _ save: (Batch) throws -> Void) throws {
        let reply = try service.ask(AIRequest(system: TranslatePrompts.checkSystem, prompt: TranslatePrompts.check(batch), schema: TranslatePrompts.checkSchema))
        guard let a = try? JSONDecoder().decode(Fixes.self, from: reply.json) else { throw AIError.badAnswer(service.choice.provider) }
        var texts = batch, count = 0
        for f in a.fixes where f.id >= 1 && f.id <= batch.count {
            guard let new = Self.apply(f.before, f.after, to: texts[f.id - 1]) else { continue }
            texts[f.id - 1] = new
            count += 1
        }
        try save(Batch(choice: service.choice.answered(by: reply.model), usage: reply.usage, items: zip(batch, texts).map { .init(source: $0, text: $1) }, names: [], fixed: count))
    }

    /// 只能換成同一個簡體字的另一種繁體寫法，而且原字要剛好出現一次
    static func apply(_ before: String, _ after: String, to text: String) -> String? {
        guard !before.isEmpty, before != after, ChineseConverter.sameSimplified(before, after), let r = text.range(of: before),
              text.range(of: before, range: text.index(after: r.lowerBound) ..< text.endIndex) == nil else { return nil }
        return text.replacingCharacters(in: r, with: after)
    }

    // MARK: - 組成新書

    public func makeBook() throws -> TranslatedBook {
        guard let info = load() else { throw TranslateError.missingSource }
        var book = try TranslatableBook(url: source)
        let r = loadResults()
        let o = info.options
        if info.method != .ai {
            let c = o.converter
            let title = o.title.isEmpty ? c.text(book.book.title) : o.title
            book.convert(c, corrections: r.texts.filter { $0.key != $0.value })
            let data = try book.epub(.init(title: title, person: c.name, other: c.text, target: o.target, identifier: Self.newIdentifier()))
            return TranslatedBook(epub: data, title: title, fixed: r.fixed, usage: r.usage, models: r.models)
        }
        var kept = Set<String>()
        for i in book.documents.indices {
            // 後面的段落先換，前面的位置才不會動（換掉的標籤留著空位，其實不會動；這樣寫比較保險）
            for u in book.documents[i].units.reversed() {
                let code = book.documents[i].markup.coded(u)
                let key = Self.trim(code.text)
                guard let t = r.texts[key] else { if !key.isEmpty { kept.insert(key) }; continue }
                var trimmedCode = code
                trimmedCode.text = key
                guard let markup = MarkupText.decoded(t, trimmedCode, strict: true) ?? MarkupText.decoded(t, trimmedCode, strict: false) else { continue }
                // 段首空兩格是排版習慣，只有中文、日文留著
                let indent = o.target.isVerticalScript ? String(code.text.prefix { $0 == "\u{3000}" }) : ""
                book.documents[i].markup.replace(u, markup: indent + markup)
            }
        }
        let title = o.title.isEmpty ? r.texts[Self.trim(book.book.title)] ?? book.book.title : o.title
        let data = try book.epub(.init(title: title, person: { r.names[$0] ?? $0 }, other: { $0 }, target: o.target, translator: r.models.joined(separator: "、"), identifier: Self.newIdentifier()))
        return TranslatedBook(epub: data, title: title, kept: kept.count, usage: r.usage, models: r.models)
    }

    /// 做完之後給人看的一句話
    public static func message(_ b: TranslatedBook, _ method: TranslateMethod) -> String {
        let who = b.models.joined(separator: "、"), cost = b.usage.total > 0 ? "（用了 \(b.usage.text)）" : ""
        if method == .ai { return "由 \(who) 翻譯" + (b.kept > 0 ? "，\(b.kept) 段 AI 答不好，保留原文" : "") + cost }
        return who.isEmpty ? "已轉換完成" : "\(who) 檢查後改了 \(b.fixed) 處" + cost
    }
}
