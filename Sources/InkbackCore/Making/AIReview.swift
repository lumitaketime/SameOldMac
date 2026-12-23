import Foundation

/// 看圖核對：大模型在一頁圖片上讀到的每一行（review/ai-scan/0001.json）
struct AIScanPage: Codable, Equatable {
    struct Line: Codable, Equatable {
        var block: Int
        var line: Int
        var text: String
        var sure: Bool
    }
    var page: Int
    var choice: AIChoice
    var lines: [Line]
    var usage: AIUsage
}

/// 糾錯：大模型在一頁文字裡提出的修改，位置已經換算成原始辨識結果的位置（review/ai-proof/0001.json）
struct AIProofPage: Codable, Equatable {
    struct Fix: Codable, Equatable {
        var block: Int
        var line: Int
        var start: Int
        var end: Int
        var before: String
        var after: String
        var reason: String
        var sure: Bool
    }
    var page: Int
    var choice: AIChoice
    var fixes: [Fix]
    var usage: AIUsage
}

public enum AIStage: String, Sendable, CaseIterable {
    case scan, proof
    public var name: String { self == .scan ? "看圖核對" : "糾錯" }
    var folder: String { "review/ai-\(rawValue)" }
}

extension MakeProject {
    func aiPage(_ stage: AIStage, _ p: Int) -> URL { root.appendingPathComponent(stage.folder).appendingPathComponent(String(format: "%04d.json", p)) }

    func loadAI<T: Decodable>(_ stage: AIStage, _ p: Int) -> T? {
        (try? Data(contentsOf: aiPage(stage, p))).flatMap { try? Self.decoder().decode(T.self, from: $0) }
    }

    func saveAI<T: Encodable>(_ stage: AIStage, _ p: Int, _ value: T) throws {
        let url = aiPage(stage, p)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder().encode(value).write(to: url, options: .atomic)
    }

    /// 這個步驟做完幾頁
    public func finishedAI(_ stage: AIStage, _ i: Info) -> Int {
        (i.pages ?? 1 ... 1).reduce(0) { $0 + (FileManager.default.fileExists(atPath: aiPage(stage, $1).path) ? 1 : 0) }
    }

    /// 丟掉這個步驟做過的結果，下次從頭做
    public func resetAI(_ stage: AIStage) { try? FileManager.default.removeItem(at: root.appendingPathComponent(stage.folder)) }

    /// 規則與大模型提出的修改，加上使用者已經決定過的
    func currentPatches(_ raw: [ScanPage], stages: [AIStage] = AIStage.allCases,
                        similar: (Character, Character) -> Double? = GlyphSimilarity.score) -> [Patch] {
        var fresh = RuleReviewer.patches(for: raw)
        for page in raw {
            if stages.contains(.scan), let s: AIScanPage = loadAI(.scan, page.page) { fresh += AIReviewRules.patches(s, page) }
            if stages.contains(.proof), let s: AIProofPage = loadAI(.proof, page.page) { fresh += AIReviewRules.patches(s, page, similar: similar) }
        }
        // 兩個步驟都提出同一處修改：留一個就好，可以自動套用的優先
        var seen: [String: Int] = [:], unique: [Patch] = []
        for p in fresh {
            if let i = seen[p.key] {
                if !unique[i].applies, p.applies { unique[i] = p }
            } else {
                seen[p.key] = unique.count
                unique.append(p)
            }
        }
        return RuleReviewer.merge(loadPatches(), with: unique)
    }

    /// 大模型改了幾處、還有幾處等使用者決定、用了多少 token
    public func aiSummary(_ i: Info) -> (applied: Int, pending: Int, usage: AIUsage) {
        let all = loadPatches()
        let human = Set(all.filter { $0.source == .human }.map(\.lineKey))
        let ai = all.filter { $0.isAI && !human.contains($0.lineKey) }
        var usage = AIUsage()
        for p in i.pages ?? 1 ... 1 {
            if let s: AIScanPage = loadAI(.scan, p) { usage = usage + s.usage }
            if let s: AIProofPage = loadAI(.proof, p) { usage = usage + s.usage }
        }
        return (ai.filter(\.applies).count, ai.filter { $0.status == .pending }.count, usage)
    }

    /// 「AI 改了 23 處，5 處等你確認（用了 12.8 萬 token）」；沒用過大模型就是 nil
    public func aiMessage(_ i: Info) -> String? {
        guard AIStage.allCases.contains(where: { finishedAI($0, i) > 0 }) else { return nil }
        let s = aiSummary(i)
        return "AI 改了 \(s.applied) 處" + (s.pending > 0 ? "，\(s.pending) 處等你確認" : "") + (s.usage.total > 0 ? "（用了 \(s.usage.text)）" : "")
    }
}

/// 大模型的回答怎麼變成修改、哪些可以自動套用（SPEC 第 9 節的硬規則）
enum AIReviewRules {
    static func patches(_ s: AIScanPage, _ page: ScanPage) -> [Patch] {
        var out: [Patch] = []
        let texts = page.lines.map(\.text)
        for (i, l) in page.lines.enumerated() {
            guard let r = s.lines.first(where: { $0.block == l.block && $0.line == l.line }) else { continue }
            let old = Array(l.text), new = Array(r.text)
            func make(_ a: Range<Int>, _ after: String, _ status: Patch.Status, _ reason: String) {
                let before = String(old[a])
                guard before != after else { return }
                out.append(Patch(id: String(format: "p%03d-b%d-l%d-v%d", l.page, l.block, l.line, a.lowerBound), page: l.page, block: l.block, line: l.line,
                                 charStart: a.lowerBound, charEnd: a.upperBound, before: before, after: after, source: .vlm,
                                 model: s.choice.label, reason: reason, status: status))
            }
            // 去掉空白再比：空白不算差異
            let ai = old.indices.filter { !old[$0].isWhitespace }, bi = new.indices.filter { !new[$0].isWhitespace }
            let own = TextCompare.similarity(l.text, r.text)
            if own < 0.5 {
                // 反而像隔壁行：對錯行了
                let near = [i - 1, i + 1].filter(texts.indices.contains).map { TextCompare.similarity(texts[$0], r.text) }.max() ?? 0
                if near > own + 0.2 { continue }
                make(0 ..< old.count, r.text, .pending, bi.isEmpty ? "圖片上這裡好像沒有字" : "和電腦的辨識結果差很多")
                continue
            }
            for d in TextCompare.differences(ai.map { old[$0] }, bi.map { new[$0] }) {
                let a: Range<Int>
                if d.a.isEmpty {
                    let at = d.a.lowerBound > 0 ? ai[d.a.lowerBound - 1] + 1 : 0
                    a = at ..< at
                } else {
                    a = ai[d.a.lowerBound] ..< ai[d.a.upperBound - 1] + 1
                }
                let after = d.b.isEmpty ? "" : String(new[bi[d.b.lowerBound] ... bi[d.b.upperBound - 1]])
                if !r.sure {
                    make(a, after, .pending, "圖片上看不太清楚")
                } else if !d.a.isEmpty, !d.b.isEmpty, TextCompare.isVariant(String(old[a]), after) {
                    make(a, after, .pending, "只差在簡繁或異體字，請看圖片決定")
                } else if d.b.isEmpty, d.a.count > 3 {
                    make(a, after, .pending, "圖片上沒有這幾個字")
                } else if d.b.count > d.a.count + 6 {
                    make(a, after, .pending, "圖片上多了這幾個字")
                } else {
                    make(a, after, .auto, "照圖片")
                }
            }
        }
        return out
    }

    static func patches(_ s: AIProofPage, _ page: ScanPage, similar: (Character, Character) -> Double?) -> [Patch] {
        s.fixes.compactMap { f in
            guard let l = page.lines.first(where: { $0.block == f.block && $0.line == f.line }) else { return nil }
            let old = Array(l.text)
            guard f.start >= 0, f.start <= f.end, f.end <= old.count, String(old[f.start ..< f.end]) == f.before, f.before != f.after,
                  !TextCompare.isVariant(f.before, f.after) else { return nil }
            let a = Array(f.before), b = Array(f.after)
            let sameLength = a.count == b.count
            // 改變字數的，差太多就不要
            guard sameLength || max(a.count, b.count) <= 3 else { return nil }
            // Vision 自己的其他候選在同一個位置也是這個字
            let fromCandidate = l.candidates.dropFirst().contains { c in
                let t = Array(c.text)
                return sameLength && t.count == old.count && String(t[f.start ..< f.end]) == f.after
            }
            let alike = sameLength && zip(a, b).allSatisfy { x, y in x == y || (similar(x, y) ?? 0) >= GlyphSimilarity.threshold }
            let ok = f.sure && sameLength && a.count <= 4 && (fromCandidate || alike)
            return Patch(id: String(format: "p%03d-b%d-l%d-m%d", l.page, l.block, l.line, f.start), page: l.page, block: l.block, line: l.line,
                         charStart: f.start, charEnd: f.end, before: f.before, after: f.after, source: .model, model: s.choice.label,
                         reason: f.reason.isEmpty ? nil : f.reason, status: ok ? .auto : .pending)
        }
    }

    /// 把「before → after」對到那一行的位置：要剛好出現一次，兩邊相同的字去掉
    static func locate(_ before: String, _ after: String, in line: [(character: Character, origin: Int?)]) -> (start: Int, end: Int, before: String, after: String)? {
        var a = Array(before), b = Array(after)
        let text = line.map(\.character)
        guard !a.isEmpty, a != b, a.count <= text.count else { return nil }
        let found = (0 ... text.count - a.count).filter { Array(text[$0 ..< $0 + a.count]) == a }
        guard found.count == 1, var at = found.first else { return nil }
        while let x = a.first, let y = b.first, x == y { a.removeFirst(); b.removeFirst(); at += 1 }
        while let x = a.last, let y = b.last, x == y { a.removeLast(); b.removeLast() }
        if a.isEmpty {
            // 純粹插入：前一個字要是沒改過的
            guard at > 0, let o = line[at - 1].origin else { return nil }
            return (o + 1, o + 1, "", String(b))
        }
        // 已經被看圖核對或規則改過的字不再改
        let origins = line[at ..< at + a.count].map(\.origin)
        guard let s = origins.first ?? nil, origins.enumerated().allSatisfy({ $0.element == s + $0.offset }) else { return nil }
        return (s, s + a.count, String(a), String(b))
    }
}

/// 請大模型看圖核對、糾錯。每頁做完就存檔，中斷後從沒做過的頁繼續。
public final class AIReviewer: @unchecked Sendable {
    /// 一次的結果。error 不是 nil：做到一半停下來了，已經做好的會保留。
    public struct Report: Sendable {
        public var error: AIError?
        /// 一直答錯而跳過的頁數
        public var skipped = 0
        public var done = 0
        public var total = 0

        /// 沒有全部做完的原因；都做完是 nil
        public func problem(_ stage: AIStage) -> String? {
            if let error { return "\(stage.name)做到 \(done)／\(total) 頁停下來：\(error.localizedDescription)" }
            return skipped > 0 ? "\(stage.name)有 \(skipped) 頁 AI 答不好，先跳過了" : nil
        }
    }

    let project: MakeProject
    let source: PageSource
    let service: AIService
    /// 一批糾錯大約幾個字
    var batchCharacters = 1500
    /// 重試前等多久（秒）
    var retryDelays: [Double] = [2, 10]
    private let lock = NSLock()
    private var stopped = false

    public init(project: MakeProject, source: PageSource, service: AIService) {
        self.project = project
        self.source = source
        self.service = service
    }

    public func cancel() {
        lock.lock(); stopped = true; lock.unlock()
        service.cancel()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    /// 做一個步驟。progress 回報（做好的頁數、總頁數）。只有被停止時才丟出錯誤。
    public func run(_ stage: AIStage, info: MakeProject.Info, progress: @escaping @Sendable (Int, Int) -> Void) throws -> Report {
        guard let range = info.pages else { throw MakeError.noPages }
        let pages = range.compactMap { project.loadPage($0) }.filter { $0.kind == .text && !$0.lines.isEmpty }
        let todo = pages.filter { !FileManager.default.fileExists(atPath: project.aiPage(stage, $0.page).path) }
        switch stage {
        case .scan:
            return try work(todo.map { [$0] }, done: pages.count - todo.count, total: pages.count, progress) { try self.scan($0[0]) }
        case .proof:
            // 上一步（規則、看圖核對）改好的文字
            let patches = Dictionary(grouping: project.currentPatches(pages, stages: [.scan])) { $0.page }
            return try work(batches(todo), done: pages.count - todo.count, total: pages.count, progress) { try self.proof($0, patches) }
        }
    }

    private func batches(_ pages: [ScanPage]) -> [[ScanPage]] {
        var out: [[ScanPage]] = []
        var size = 0
        for p in pages {
            let n = p.lines.reduce(0) { $0 + $1.text.count }
            if out.isEmpty || size + n > batchCharacters {
                out.append([p])
                size = n
            } else {
                out[out.count - 1].append(p)
                size += n
            }
        }
        return out
    }

    private func work(_ jobs: [[ScanPage]], done start: Int, total: Int, _ progress: @escaping @Sendable (Int, Int) -> Void,
                      _ body: @escaping ([ScanPage]) throws -> Void) throws -> Report {
        progress(start, total)
        let state = NSLock()
        var next = 0, done = start, report = Report(), failures = 0
        DispatchQueue.concurrentPerform(iterations: max(1, min(service.parallel, jobs.count))) { _ in
            while !self.isCancelled {
                state.lock()
                guard next < jobs.count, report.error == nil else { state.unlock(); return }
                let job = jobs[next]
                next += 1
                state.unlock()
                do {
                    try self.retrying { try body(job) }
                    state.lock(); failures = 0; done += job.count; let n = done; state.unlock()
                    progress(n, total)
                } catch {
                    let e = error as? AIError ?? .failed(self.service.choice.provider, error.localizedDescription)
                    state.lock()
                    failures += 1
                    // 偶爾一頁答不好就跳過；連著三次，或是沒登入、用量到上限這種問題，就停下來
                    if e.isWorthRetrying, e != .network(self.service.choice.provider), failures < 3 {
                        report.skipped += job.count
                    } else if report.error == nil {
                        report.error = e
                    }
                    state.unlock()
                }
            }
        }
        if isCancelled { throw MakeError.cancelled }
        report.done = done
        report.total = total
        // 全部都沒做成：不能只說「跳過」
        if report.error == nil, report.skipped > 0, done == start { report.error = .badAnswer(service.choice.provider) }
        return report
    }

    private func retrying(_ body: () throws -> Void) throws {
        for delay in retryDelays {
            do { return try body() } catch let e as AIError where e.isWorthRetrying && !isCancelled {
                let end = Date().addingTimeInterval(delay)
                while Date() < end, !isCancelled { Thread.sleep(forTimeInterval: 0.1) }
            }
        }
        try body()
    }

    // MARK: - 看圖核對

    private struct ScanAnswer: Decodable {
        struct Line: Decodable { var id: Int; var text: String; var sure: Bool? }
        var lines: [Line]
    }

    private func scan(_ page: ScanPage) throws {
        guard let image = source.jpeg(page: page.page, rect: [0, 0, 1, 1], maxDimension: 2200) else { throw MakeError.badPage(page.page) }
        let reply = try service.ask(AIRequest(system: AIPrompts.scanSystem, prompt: AIPrompts.scan(page), image: image, schema: AIPrompts.scanSchema))
        guard let answer = try? JSONDecoder().decode(ScanAnswer.self, from: reply.json) else { throw AIError.badAnswer(service.choice.provider) }
        var lines: [Int: AIScanPage.Line] = [:]
        for a in answer.lines where a.id >= 1 && a.id <= page.lines.count && lines[a.id] == nil {
            let l = page.lines[a.id - 1]
            let text = a.text.replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespaces)
            lines[a.id] = .init(block: l.block, line: l.line, text: text, sure: a.sure ?? true)
        }
        // 漏答太多行：重問
        guard Double(lines.count) >= 0.8 * Double(page.lines.count) else { throw AIError.badAnswer(service.choice.provider) }
        try project.saveAI(.scan, page.page, AIScanPage(page: page.page, choice: service.choice, lines: lines.sorted { $0.key < $1.key }.map(\.value), usage: reply.usage))
    }

    // MARK: - 糾錯

    private struct ProofAnswer: Decodable {
        struct Fix: Decodable { var id: Int; var before: String; var after: String; var reason: String?; var sure: Bool? }
        var fixes: [Fix]
    }

    private func proof(_ pages: [ScanPage], _ patches: [Int: [Patch]]) throws {
        var lines: [(line: ScanLine, text: [(character: Character, origin: Int?)], locked: Bool)] = []
        for p in pages {
            let mine = Dictionary(grouping: patches[p.page] ?? []) { "\($0.block)-\($0.line)" }
            for l in p.lines {
                let list = mine["\(l.block)-\(l.line)"] ?? []
                let human = list.filter { $0.source == .human }
                lines.append((l, Patch.applied(human.isEmpty ? list : human, to: l.text), !human.isEmpty))
            }
        }
        let shown = lines.map { l -> (text: String, others: [String]) in
            // 電腦沒把握的行附上其他候選
            let others = l.line.confidence < 0.5 ? Array(l.line.candidates.dropFirst().prefix(2).map(\.text)) : []
            return (String(l.text.map(\.character)), others)
        }
        let reply = try service.ask(AIRequest(system: AIPrompts.proofSystem, prompt: AIPrompts.proof(shown), schema: AIPrompts.proofSchema))
        guard let answer = try? JSONDecoder().decode(ProofAnswer.self, from: reply.json) else { throw AIError.badAnswer(service.choice.provider) }
        var fixes: [Int: [AIProofPage.Fix]] = [:]
        for f in answer.fixes where f.id >= 1 && f.id <= lines.count && !lines[f.id - 1].locked {
            let l = lines[f.id - 1]
            guard let at = AIReviewRules.locate(f.before, f.after, in: l.text) else { continue }
            fixes[l.line.page, default: []].append(.init(block: l.line.block, line: l.line.line, start: at.start, end: at.end, before: at.before,
                                                         after: at.after, reason: String((f.reason ?? "").prefix(60)), sure: f.sure ?? false))
        }
        for (i, p) in pages.enumerated() {
            // 用量記在這一批的第一頁
            try project.saveAI(.proof, p.page, AIProofPage(page: p.page, choice: service.choice, fixes: fixes[p.page] ?? [], usage: i == 0 ? reply.usage : AIUsage()))
        }
    }
}
