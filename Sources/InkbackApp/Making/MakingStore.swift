import AppKit
import Observation
import InkbackCore

/// 還沒開始的一本書：使用者正在確認書名和選項
struct MakeDraft: Identifiable {
    let id = UUID()
    let url: URL
    let pageCount: Int
    var options: MakeOptions
    var preview: NSImage?
    /// 原本的檔名（從書架拿來轉的，檔名是一串代號，改記書名）
    var sourceName = ""
}

/// 一次拖進好幾份 PDF（或一個資料夾）：列成一張表，共用的選項設定一次
struct MakeBatch: Identifiable {
    struct Item: Identifiable {
        var draft: MakeDraft
        var included: Bool
        /// 同一份 PDF 已經做過，或正在製書中
        var known: Bool
        var id: UUID { draft.id }
    }
    let id = UUID()
    var items: [Item]
    var direction = MakeOptions.Direction.auto
    var layout = MakeOptions.Direction.auto
    var ai: AIPlan?

    var chosen: [Item] { items.filter(\.included) }
}

/// 製書中的一本書
struct MakeJob: Identifiable {
    enum Phase: Equatable { case waiting, recognizing, reviewing, exporting, paused, failed, done }
    var info: MakeProject.Info
    var phase: Phase
    /// 正在做（或停在）哪一個 AI 步驟
    var stage: AIStage?
    var done = 0
    var total = 0
    /// 這次開始辨識的時間與當時已完成的頁數，用來估剩餘時間
    var started: Date?
    var startedFrom = 0

    var id: String { info.id }
    var isActive: Bool { phase == .recognizing || phase == .reviewing || phase == .exporting || phase == .waiting }
    var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }

    var remaining: String? {
        guard phase == .recognizing || phase == .reviewing, let started, done - startedFrom >= 3 else { return nil }
        let perPage = Date().timeIntervalSince(started) / Double(done - startedFrom)
        let seconds = perPage * Double(total - done)
        if seconds < 60 { return "剩不到 1 分鐘" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "大約還要 \(minutes) 分鐘" : "大約還要 \(minutes / 60) 小時 \(minutes % 60) 分鐘"
    }

    var statusText: String {
        switch phase {
        case .waiting: return "排隊中"
        case .recognizing: return total == 0 ? "正在準備…" : "辨識文字：\(done)／\(total) 頁"
        case .reviewing:
            let who = (stage == .scan ? info.options.ai?.scan : info.options.ai?.proof)?.label ?? "AI"
            return total == 0 ? "正在連接 \(who)…" : "\(who) \(stage?.name ?? "核對")：\(done)／\(total) 頁"
        case .exporting: return "正在整理章節、產生 EPUB…"
        case .paused:
            if let stage { return total > 0 ? "已停止，\(stage.name)做到 \(done)／\(total) 頁" : "已停止，\(stage.name)還沒做完" }
            return "已停止，做到 \(done)／\(total) 頁"
        case .failed: return info.message ?? "轉換失敗"
        case .done:
            return (["完成，已放上書架", info.aiMessage].compactMap { $0 }.joined(separator: "。")) + (info.aiProblem.map { "\n" + $0 } ?? "")
        }
    }
}

/// 掃描 PDF → 書：排隊、進度、停止與繼續。一次做一本，每頁做完就存檔。
@MainActor
@Observable
final class MakingStore {
    static let shared = MakingStore()

    private(set) var jobs: [MakeJob] = []
    var drafts: [MakeDraft] = []
    var batch: MakeBatch?
    /// 正在讀取拖進來的 PDF：讀了幾份、共幾份
    private(set) var reading: (done: Int, total: Int)?
    @ObservationIgnored private var maker: BookMaker?
    @ObservationIgnored private var reviewer: AIReviewer?
    /// 只重新輸出的書（換版式、校對完更新書），不必排隊
    @ObservationIgnored private var exporting: Set<String> = []
    /// 還在輸出時又改了字：做完再輸出一次
    @ObservationIgnored private var exportAgain: Set<String> = []
    /// 自動測試用的假 AI
    @ObservationIgnored var serviceForTesting: ((AIChoice) -> AIService)?
    @ObservationIgnored private var runningID: String?
    /// 按了停止，但辨識還沒真的開始（正在打開 PDF）
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var removedWhileRunning: Set<String> = []

    private var root: URL { LibraryStore.shared.paths.projects }
    var activeCount: Int { jobs.filter { $0.phase != .done }.count }
    var paused: [MakeJob] { jobs.filter { $0.phase == .paused } }
    var stoppable: [MakeJob] { jobs.filter { [.waiting, .recognizing, .reviewing].contains($0.phase) } }

    /// 書架上的這本書是哪一次製書做出來的；不是 Inkback 做的是 nil
    func job(forBook id: String) -> MakeJob? { jobs.first { $0.info.bookID == id } }

    private init() { load() }

    func project(_ id: String) -> MakeProject { MakeProject(root: root.appendingPathComponent(id, isDirectory: true)) }

    private func load() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        jobs = dirs.compactMap { dir in
            let p = MakeProject(root: dir)
            guard let info = try? p.loadInfo() else { return nil }
            var job = MakeJob(info: info, phase: .paused)
            job.total = info.pages?.count ?? 0
            job.done = p.finishedPages(info)
            switch info.status {
            case .done: job.phase = .done
            case .failed: job.phase = .failed
            case .waiting, .running, .paused:
                job.phase = .paused      // 上次關掉 App 時還沒做完
                // 字都辨識完了：是停在 AI 的步驟
                if job.total > 0, job.done == job.total, let ai = info.options.ai, !ai.isEmpty {
                    job.stage = ai.scan != nil && p.finishedAI(.scan, info) == 0 || ai.proof == nil ? .scan : .proof
                    (job.done, job.total) = (0, 0)
                }
            }
            return job
        }.sorted { $0.info.created > $1.info.created }
    }

    // MARK: - 加入

    /// 書架上的 PDF 轉成文字書；書架上那一份不動
    func propose(shelf book: BookRecord) async {
        WindowOpener.openLibrary()
        let count = drafts.count
        await propose([LibraryStore.shared.paths.file(book)])
        guard drafts.count > count else { return }
        drafts[drafts.count - 1].options.title = book.title
        drafts[drafts.count - 1].options.author = book.author
        drafts[drafts.count - 1].sourceName = book.title + ".pdf"
        if book.vertical { drafts[drafts.count - 1].options.direction = .vertical }
    }

    /// 拖進來的 PDF：先跳出確認視窗；一次好幾份就列成一張表
    func propose(_ urls: [URL]) async {
        var errors: [String] = [], found: [MakeDraft] = []
        let many = urls.count > 1
        defer { reading = nil }
        for (i, url) in urls.enumerated() {
            if many { reading = (i, urls.count) }
            do {
                let (count, title, author, jpeg) = try await Task.detached(priority: .userInitiated) { () -> (Int, String?, String?, Data?) in
                    let pages = try PDFPages(url: url)
                    let info = pages.documentInfo
                    return (pages.pageCount, info.title, info.author, many ? nil : pages.jpeg(page: 1, rect: [0, 0, 1, 1], maxDimension: 700))
                }.value
                let fileName = url.deletingPathExtension().lastPathComponent
                // 掃描軟體常把檔名或「untitled」寫進 PDF 的書名，檔名通常比較準
                let useful = title.flatMap { t in t.contains(where: TextCleaner.isCJK) ? t : nil }
                var draft = MakeDraft(url: url, pageCount: count, options: MakeOptions(title: useful ?? fileName, author: author ?? ""))
                let ai = AIStore.shared.settings.plan
                draft.options.ai = ai.isEmpty ? nil : ai
                draft.sourceName = url.lastPathComponent
                draft.preview = jpeg.flatMap(NSImage.init(data:))
                found.append(draft)
            } catch {
                errors.append("「\(url.lastPathComponent)」：\(error.localizedDescription)")
            }
        }
        if found.count > 1 {
            batch = MakeBatch(items: found.map { d in
                let known = jobs.contains { $0.info.sourceName == d.sourceName && $0.info.pageCount == d.pageCount }
                return MakeBatch.Item(draft: d, included: !known, known: known)
            }, ai: found[0].options.ai)
        } else {
            drafts += found
        }
        if !errors.isEmpty { LibraryStore.shared.alertMessage = "下列檔案無法轉換：\n\n" + errors.joined(separator: "\n") }
    }

    /// 整批排隊
    func start(_ b: MakeBatch) async {
        batch = nil
        for item in b.chosen {
            var d = item.draft
            d.options.title = d.options.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if d.options.title.isEmpty { d.options.title = d.url.deletingPathExtension().lastPathComponent }
            d.options.author = d.options.author.trimmingCharacters(in: .whitespacesAndNewlines)
            (d.options.direction, d.options.layout, d.options.ai) = (b.direction, b.layout, b.ai)
            await start(d)
        }
    }

    func start(_ draft: MakeDraft) async {
        drafts.removeAll { $0.id == draft.id }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let id = stamp.string(from: Date()) + "-" + String(UUID().uuidString.prefix(4)).lowercased()
        let info = MakeProject.Info(id: id, sourceName: draft.sourceName, pageCount: draft.pageCount, options: draft.options)
        let p = project(id), source = draft.url
        do {
            try p.saveInfo(info)
            try await Task.detached(priority: .userInitiated) { try FileManager.default.copyItem(at: source, to: p.source) }.value
        } catch {
            try? FileManager.default.removeItem(at: p.root)
            LibraryStore.shared.alertMessage = "「\(source.lastPathComponent)」無法複製到書庫：\(error.localizedDescription)"
            return
        }
        var job = MakeJob(info: info, phase: .waiting)
        job.total = info.pages?.count ?? 0
        jobs.insert(job, at: 0)
        runNext()
    }

    // MARK: - 控制

    func resume(_ id: String) {
        update(id) { $0.phase = .waiting; $0.info.message = nil }
        runNext()
    }

    func resumeAll() {
        for job in paused { update(job.id) { $0.phase = .waiting; $0.info.message = nil } }
        runNext()
    }

    /// 還在排隊的先停，才不會停了一本又開始下一本
    func stopAll() {
        for job in stoppable.sorted(by: { $0.phase == .waiting && $1.phase != .waiting }) { stop(job.id) }
    }

    /// 用 AI 核對做好的書
    func review(_ id: String, _ plan: AIPlan, redo: Bool) {
        guard let job = jobs.first(where: { $0.id == id }), !job.isActive else { return }
        if redo {
            if plan.scan != nil { project(id).resetAI(.scan) }
            if plan.proof != nil { project(id).resetAI(.proof) }
        }
        update(id) { $0.info.options.ai = plan }
        resume(id)
    }

    /// 用現有的結果重新做成書，不再問 AI。不必等別本書。
    func export(_ id: String) {
        // 正在做的：做完再輸出一次，才不會漏掉剛改的字
        if runningID == id || exporting.contains(id) { exportAgain.insert(id); return }
        update(id) { $0.phase = .exporting; $0.stage = nil; $0.info.message = nil }
        guard let info = jobs.first(where: { $0.id == id })?.info else { return }
        exporting.insert(id)
        Task { await runExport(info) }
    }

    /// 拿掉 AI 自動改的字（使用者自己採用的保留）
    func removeAI(_ id: String) {
        AIStage.allCases.forEach(project(id).resetAI)
        update(id) { $0.info.options.ai = nil; $0.info.aiProblem = nil }
        export(id)
    }

    func stop(_ id: String) {
        if runningID == id {
            stopRequested = true
            maker?.cancel()
            reviewer?.cancel()
        } else {
            update(id) { $0.phase = .paused }
        }
    }

    /// 刪掉製書資料（書架上做好的書不受影響）
    func remove(_ id: String) {
        if runningID == id {
            removedWhileRunning.insert(id)
            maker?.cancel()
            reviewer?.cancel()
        } else if exporting.contains(id) {
            removedWhileRunning.insert(id)
        } else {
            try? FileManager.default.removeItem(at: project(id).root)
        }
        jobs.removeAll { $0.id == id }
    }

    /// 換版式（橫排／直排）重新輸出，不必重新辨識
    func relayout(_ id: String, _ layout: MakeOptions.Direction) {
        update(id) { $0.info.options.layout = layout }
        export(id)
    }

    /// App 要關掉了：不留下還在跑的 AI 程式和暫存的書頁
    func quit() {
        reviewer?.cancel()
        AIFolder.removeAll()
    }

    private func update(_ id: String, _ change: (inout MakeJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    private func runNext() {
        guard runningID == nil, let job = jobs.last(where: { $0.phase == .waiting }) else { return }
        runningID = job.id
        stopRequested = false
        update(job.id) {
            $0.phase = .recognizing
            $0.started = Date()
            // 停在 AI 步驟的，頁數是那個步驟的，要重新算
            if $0.stage != nil { ($0.done, $0.total) = (0, 0) }
            $0.stage = nil
            $0.startedFrom = $0.done
        }
        Task { await run(job.info) }
    }

    private func run(_ start: MakeProject.Info) async {
        let id = start.id, p = project(id)
        // 轉換時不要讓 Mac 閒置睡著，也不要讓系統放慢 App
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "正在辨識書頁")
        var info = start
        info.status = .running
        try? p.saveInfo(info)
        do {
            let pages = try await Task.detached { try PDFPages(url: p.source) }.value
            let maker = BookMaker(project: p, source: pages, recognizer: VisionRecognizer())
            self.maker = maker
            if stopRequested || removedWhileRunning.contains(id) { maker.cancel() }
            let first = info
            info = try await Task.detached(priority: .userInitiated) { () throws -> MakeProject.Info in
                var i = first
                try maker.recognize(info: &i) { done, total in
                    Task { @MainActor in
                        MakingStore.shared.update(id) {
                            guard $0.phase == .recognizing else { return }      // 晚到的進度，不要蓋掉 AI 步驟的
                            if $0.total == 0 || $0.done == 0 { $0.startedFrom = done }
                            $0.done = max($0.done, done)
                            $0.total = total
                        }
                    }
                }
                return i
            }.value
            // 沒有 AI、AI 沒做完，都還是會做成書
            info.aiProblem = try await review(info, pages)
            try await publish(&info, maker)
        } catch MakeError.cancelled {
            info.status = .paused
            update(id) { $0.phase = .paused }
        } catch {
            info.status = .failed
            info.message = "轉換失敗：\(error.localizedDescription)"
            update(id) { $0.phase = .failed }
        }
        ProcessInfo.processInfo.endActivity(activity)
        maker = nil
        reviewer = nil
        runningID = nil
        finish(info)
        runNext()
    }

    private func runExport(_ start: MakeProject.Info) async {
        let id = start.id, p = project(id)
        var info = start
        do {
            let maker = try await Task.detached(priority: .userInitiated) {
                BookMaker(project: p, source: try PDFPages(url: p.source), recognizer: VisionRecognizer())
            }.value
            try await publish(&info, maker)
        } catch {
            info.status = .failed
            info.message = "產生 EPUB 失敗：\(error.localizedDescription)"
            update(id) { $0.phase = .failed }
        }
        exporting.remove(id)
        finish(info)
    }

    /// 產生 EPUB，放上書架
    private func publish(_ info: inout MakeProject.Info, _ maker: BookMaker) async throws {
        let id = info.id, p = project(id)
        update(id) { $0.phase = .exporting; $0.stage = nil }
        let ready = info
        let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
            try maker.export(info: ready)
            return try Data(contentsOf: p.epub)
        }.value
        guard !removedWhileRunning.contains(id) else { return }
        let book = try await LibraryStore.shared.addMadeBook(data, name: info.options.title, replacing: info.bookID)
        update(id) { $0.info.bookID = book }
        info.bookID = book
        info.status = .done
        info.finished = Date()
        info.message = nil
        let made = info
        info.aiMessage = await Task.detached { p.aiMessage(made) }.value
        update(id) { $0.phase = .done; $0.total = ready.pages?.count ?? 0; $0.done = $0.total }
    }

    private func finish(_ info: MakeProject.Info) {
        let id = info.id, again = exportAgain.remove(id) != nil
        if removedWhileRunning.remove(id) != nil {
            try? FileManager.default.removeItem(at: project(id).root)
            return
        }
        try? project(id).saveInfo(info)
        update(id) { $0.info = info }
        if again, info.status == .done { export(id) }
    }

    /// 依序做看圖核對與糾錯。回傳沒做完的原因；按了停止會丟出 cancelled。
    private func review(_ info: MakeProject.Info, _ pages: PDFPages) async throws -> String? {
        let id = info.id, p = project(id)
        var problem: String?
        for (stage, choice) in [(AIStage.scan, info.options.ai?.scan), (.proof, info.options.ai?.proof)] {
            guard let choice else { continue }
            if stopRequested || removedWhileRunning.contains(id) { throw MakeError.cancelled }
            update(id) { ($0.phase, $0.stage, $0.done, $0.total, $0.started) = (.reviewing, stage, 0, 0, nil) }
            let service: AIService
            do {
                if let make = serviceForTesting {
                    service = make(choice)
                } else {
                    service = try await AIPrograms.service(for: choice, localServer: AIStore.shared.settings.localServer)
                }
            } catch {
                return "\(stage.name)沒有開始：\(error.localizedDescription)"
            }
            let reviewer = AIReviewer(project: p, source: pages, service: service)
            self.reviewer = reviewer
            if stopRequested || removedWhileRunning.contains(id) { throw MakeError.cancelled }
            let report = try await Task.detached(priority: .userInitiated) {
                try reviewer.run(stage, info: info) { done, total in
                    Task { @MainActor in
                        MakingStore.shared.update(id) {
                            guard $0.phase == .reviewing, $0.stage == stage else { return }
                            if $0.started == nil { $0.started = Date(); $0.startedFrom = done }
                            $0.done = max($0.done, done)
                            $0.total = total
                        }
                    }
                }
            }.value
            problem = report.problem(stage) ?? problem
            if report.error != nil { return problem }
        }
        return problem
    }

    // MARK: - 另存

    enum ExportKind { case epub, text, markdown }

    func saveAs(_ id: String, _ kind: ExportKind) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let p = project(id)
        let (source, ext): (URL, String) = switch kind {
        case .epub: (p.epub, "epub")
        case .text: (p.text, "txt")
        case .markdown: (p.markdown, "md")
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = job.info.options.title.replacingOccurrences(of: "/", with: "／") + "." + ext
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            let data = try Data(contentsOf: source)
            try data.write(to: target, options: .atomic)
        } catch {
            LibraryStore.shared.alertMessage = "無法儲存：\(error.localizedDescription)"
        }
    }

    func showInFinder(_ id: String) {
        let p = project(id)
        let target = FileManager.default.fileExists(atPath: p.epub.path) ? p.epub : p.root
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }
}
