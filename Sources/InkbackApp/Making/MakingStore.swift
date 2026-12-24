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
            let who = (stage == .scan ? info.options.ai?.scan : info.options.ai?.proof)?.provider.name ?? "AI"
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
    @ObservationIgnored private var maker: BookMaker?
    @ObservationIgnored private var reviewer: AIReviewer?
    /// 只重新輸出，不再問 AI（換版式、校對完更新書）
    @ObservationIgnored private var exportOnly: Set<String> = []
    /// 自動測試用的假 AI
    @ObservationIgnored var serviceForTesting: ((AIChoice) -> AIService)?
    @ObservationIgnored private var runningID: String?
    /// 按了停止，但辨識還沒真的開始（正在打開 PDF）
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var removedWhileRunning: Set<String> = []

    private var root: URL { LibraryStore.shared.paths.projects }
    var activeCount: Int { jobs.filter { $0.phase != .done }.count }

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

    /// 拖進來的 PDF：先跳出確認視窗
    func propose(_ urls: [URL]) async {
        var errors: [String] = []
        for url in urls {
            do {
                let (count, title, author, jpeg) = try await Task.detached(priority: .userInitiated) { () -> (Int, String?, String?, Data?) in
                    let pages = try PDFPages(url: url)
                    let info = pages.documentInfo
                    return (pages.pageCount, info.title, info.author, pages.jpeg(page: 1, rect: [0, 0, 1, 1], maxDimension: 700))
                }.value
                let fileName = url.deletingPathExtension().lastPathComponent
                // 掃描軟體常把檔名或「untitled」寫進 PDF 的書名，檔名通常比較準
                let useful = title.flatMap { t in t.contains(where: TextCleaner.isCJK) ? t : nil }
                var draft = MakeDraft(url: url, pageCount: count, options: MakeOptions(title: useful ?? fileName, author: author ?? ""))
                let ai = AIStore.shared.settings.plan
                draft.options.ai = ai.isEmpty ? nil : ai
                draft.preview = jpeg.flatMap(NSImage.init(data:))
                drafts.append(draft)
            } catch {
                errors.append("「\(url.lastPathComponent)」：\(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { LibraryStore.shared.alertMessage = "下列檔案無法轉換：\n\n" + errors.joined(separator: "\n") }
    }

    func start(_ draft: MakeDraft) async {
        drafts.removeAll { $0.id == draft.id }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let id = stamp.string(from: Date()) + "-" + String(UUID().uuidString.prefix(4)).lowercased()
        let info = MakeProject.Info(id: id, sourceName: draft.url.lastPathComponent, pageCount: draft.pageCount, options: draft.options)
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

    /// 用現有的結果重新做成書，不再問 AI
    func export(_ id: String) {
        exportOnly.insert(id)
        resume(id)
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
            if exportOnly.remove(id) == nil { info.aiProblem = try await review(info, pages) }
            update(id) { $0.phase = .exporting; $0.stage = nil }
            let ready = info
            let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                try maker.export(info: ready)
                return try Data(contentsOf: p.epub)
            }.value
            if !removedWhileRunning.contains(id) {
                let old = info.bookID
                info.bookID = try await LibraryStore.shared.addMadeBook(data, name: info.options.title, replacing: old)
                info.status = .done
                info.finished = Date()
                let made = info
                info.aiMessage = await Task.detached { p.aiMessage(made) }.value
                info.message = nil
            }
            update(id) { $0.phase = .done; $0.total = ready.pages?.count ?? 0; $0.done = $0.total }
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
        exportOnly.remove(id)
        runningID = nil
        if removedWhileRunning.remove(id) != nil {
            try? FileManager.default.removeItem(at: p.root)
        } else {
            try? p.saveInfo(info)
            update(id) { $0.info = info }
        }
        runNext()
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
