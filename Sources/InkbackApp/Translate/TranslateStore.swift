import AppKit
import Observation
import InkbackCore

/// 用 AI 翻譯（或檢查）中的一本書
struct TranslateJob: Identifiable {
    enum Phase: Equatable { case waiting, running, finishing, paused, failed, done }
    var info: BookTranslator.Info
    var phase: Phase
    var started: Date?
    var startedFrom = 0

    var id: String { info.id }
    var isActive: Bool { phase == .waiting || phase == .running || phase == .finishing }
    var fraction: Double { info.total > 0 ? Double(info.done) / Double(info.total) : 0 }
    var title: String { "《\(info.sourceTitle)》→ \(info.options.target.name)" }

    private var who: String { info.options.ai?.label ?? "AI" }
    private var action: String { info.method == .ai ? "翻譯" : "檢查" }

    var statusText: String {
        let count = "\(info.done)／\(info.total) 段"
        switch phase {
        case .waiting: return "排隊中，用 \(who)"
        case .running: return info.total == 0 ? "正在連接 \(who)…" : "\(who) \(action)中：\(count)"
        case .finishing: return "正在產生 EPUB…"
        case .paused:
            let where_ = info.total > 0 ? "已停止，做到 \(count)" : "已停止"
            return where_ + (info.error.map { "。\($0)" } ?? "，用 \(who)")
        case .failed: return info.error ?? "翻譯失敗"
        case .done: return "完成，已放上書架" + (info.message.map { "。\($0)" } ?? "")
        }
    }

    var remaining: String? {
        guard phase == .running, let started, info.done - startedFrom >= 10 else { return nil }
        let seconds = Date().timeIntervalSince(started) / Double(info.done - startedFrom) * Double(info.total - info.done)
        if seconds < 60 { return "剩不到 1 分鐘" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "大約還要 \(minutes) 分鐘" : "大約還要 \(minutes / 60) 小時 \(minutes % 60) 分鐘"
    }
}

/// 翻譯：簡繁互換馬上做完；用 AI 的排隊，一次做一本，做好一批存一批
@MainActor
@Observable
final class TranslateStore {
    static let shared = TranslateStore()

    private(set) var jobs: [TranslateJob] = []
    /// 正在這台 Mac 上轉換的書名
    private(set) var converting: String?
    /// 要顯示「翻譯…」視窗的書（視窗在書庫裡）
    var asking: BookRecord?
    @ObservationIgnored private var runner: BookTranslator?
    @ObservationIgnored private var runningID: String?
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var removedWhileRunning: Set<String> = []
    /// 自動測試用的假 AI
    @ObservationIgnored var serviceForTesting: ((AIChoice) -> AIService)?

    private var library: LibraryStore { LibraryStore.shared }
    private var root: URL { LibraryStore.shared.paths.translations }
    var activeCount: Int { jobs.filter { $0.phase != .done }.count }

    /// 從選單、閱讀視窗或製書那一列選了「翻譯…」
    func ask(_ id: String) {
        guard let book = library.book(id), !book.isPDF else { return }
        WindowOpener.openLibrary()
        asking = book
    }

    private init() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        jobs = dirs.compactMap { BookTranslator(folder: $0).load() }.map { info in
            // 上次關掉 App 時還沒做完的，停在那裡
            TranslateJob(info: info, phase: info.resultID != nil ? .done : .paused)
        }.sorted { $0.info.created > $1.info.created }
    }

    private func translator(_ id: String) -> BookTranslator { BookTranslator(folder: root.appendingPathComponent(id)) }

    // MARK: - 開始

    /// 簡繁互換：回傳新書的 ID；要用 AI 的加入排隊，回傳 nil
    @discardableResult
    func start(_ book: BookRecord, _ options: TranslateOptions, _ method: TranslateMethod) async -> String? {
        let epub = library.paths.epub(book.id)
        do {
            guard method == .convert else {
                let root = self.root
                let info = try await Task.detached(priority: .userInitiated) {
                    try BookTranslator.create(in: root, epub: epub, bookID: book.id, title: book.title, options: options, method: method).1
                }.value
                jobs.insert(TranslateJob(info: info, phase: .waiting), at: 0)
                runNext()
                return nil
            }
            converting = book.title
            defer { converting = nil }
            let made = try await Task.detached(priority: .userInitiated) { try BookTranslator.convert(epub: epub, options: options) }.value
            let id = try await library.addTranslation(made, of: book.id, note: "由 Inkback 轉成\(options.target.name)", sameLength: !options.taiwanWords)
            library.notice = ShelfNotice(text: "\(options.target.name)版《\(made.title)》已放上書架，原書沒有改動", bookID: id)
            return id
        } catch {
            library.alertMessage = "《\(book.title)》沒有轉換成功：\(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - 控制

    func resume(_ id: String, with choice: AIChoice? = nil) {
        update(id) {
            $0.phase = .waiting
            $0.info.error = nil
            if let choice { $0.info.options.ai = choice }
        }
        if let info = jobs.first(where: { $0.id == id })?.info { try? translator(id).save(info) }
        runNext()
    }

    func stop(_ id: String) {
        if runningID == id {
            stopRequested = true
            runner?.cancel()
        } else {
            update(id) { $0.phase = .paused }
        }
    }

    /// 拿掉這一列；書架上翻好的書不受影響
    func remove(_ id: String) {
        if runningID == id {
            removedWhileRunning.insert(id)
            runner?.cancel()
        } else {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(id))
        }
        jobs.removeAll { $0.id == id }
    }

    func quit() { runner?.cancel() }

    private func update(_ id: String, _ change: (inout TranslateJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    // MARK: - 執行

    private func runNext() {
        guard runningID == nil, let job = jobs.last(where: { $0.phase == .waiting }) else { return }
        runningID = job.id
        stopRequested = false
        update(job.id) { $0.phase = .running; $0.started = nil }
        Task { await run(job.info) }
    }

    private func run(_ start: BookTranslator.Info) async {
        let id = start.id, t = translator(id)
        var info = start
        info.error = nil
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "正在翻譯")
        runner = t
        do {
            guard let choice = info.options.ai else { throw TranslateError.needsAI(info.options.target.name) }
            let service: AIService
            if let make = serviceForTesting { service = make(choice) } else {
                service = try await AIPrograms.service(for: choice, localServer: AIStore.shared.settings.localServer)
            }
            if stopRequested || removedWhileRunning.contains(id) { throw MakeError.cancelled }
            let report = try await Task.detached(priority: .userInitiated) {
                try t.run(service: service) { done, total in
                    Task { @MainActor in
                        TranslateStore.shared.update(id) {
                            guard $0.phase == .running else { return }
                            if $0.started == nil { $0.started = Date(); $0.startedFrom = done }
                            $0.info.done = max($0.info.done, done)
                            $0.info.total = total
                        }
                    }
                }
            }.value
            (info.done, info.total) = (report.done, report.total)
            if let e = report.error {
                info.error = e.localizedDescription
                update(id) { $0.phase = .paused }
            } else {
                update(id) { $0.phase = .finishing }
                let made = try await Task.detached(priority: .userInitiated) { try t.makeBook() }.value
                if !removedWhileRunning.contains(id) {
                    let note = info.method == .ai ? "由 \(made.models.joined(separator: "、")) 翻譯" : "由 Inkback 轉成\(info.options.target.name)，\(made.models.joined(separator: "、")) 檢查"
                    let old = info.resultID
                    let book = try await library.addTranslation(made, of: info.bookID, note: note, sameLength: info.method != .ai && !info.options.taiwanWords)
                    if let old, old != book { library.remove(old) }
                    info.resultID = book
                    info.message = BookTranslator.message(made, info.method)
                    update(id) { $0.phase = .done }
                    library.notice = ShelfNotice(text: "\(info.options.target.name)版《\(made.title)》已放上書架，原書沒有改動", bookID: book)
                }
            }
        } catch MakeError.cancelled {
            if let j = jobs.first(where: { $0.id == id }) { (info.done, info.total) = (j.info.done, j.info.total) }
            update(id) { $0.phase = .paused }
        } catch AIError.cancelled {
            if let j = jobs.first(where: { $0.id == id }) { (info.done, info.total) = (j.info.done, j.info.total) }
            update(id) { $0.phase = .paused }
        } catch let e as AIError {
            // 沒登入、沒打開本機模型：修好之後可以繼續
            info.error = e.localizedDescription
            update(id) { $0.phase = .paused }
        } catch {
            info.error = "翻譯失敗：\(error.localizedDescription)"
            update(id) { $0.phase = .failed }
        }
        ProcessInfo.processInfo.endActivity(activity)
        runner = nil
        runningID = nil
        if removedWhileRunning.remove(id) != nil {
            try? FileManager.default.removeItem(at: t.folder)
        } else {
            try? t.save(info)
            update(id) { $0.info = info }
        }
        runNext()
    }
}
