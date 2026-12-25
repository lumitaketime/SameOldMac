import AppKit
import Observation
import InkbackCore
import ReaderKit

/// 書架上的一本書：EPUB，或直接拿來讀的 PDF
struct BookRecord: Codable, Identifiable, Equatable {
    /// 書檔內容的指紋，也是 Books/ 裡的檔名
    var id: String
    var title: String
    var author: String
    var added: Date
    var lastOpened: Date?
    var position: BookPosition?
    /// 全書讀到的比例（0～1）
    var progress: Double = 0
    var vertical: Bool = false
    var hasCover: Bool = false
    var isSample: Bool = false
    /// 沒寫的是 EPUB（0.3 版以前的書庫）
    var content: ReaderContent?
    /// PDF 的翻頁方向、封面要不要自己一頁
    var pageOptions: PageBookOptions?
    /// 「由 Claude Opus 5.6 翻譯」；不是翻譯來的書是 nil
    var note: String?

    var isPDF: Bool { content == .pdf }
    var isNew: Bool { lastOpened == nil }
    var isFinished: Bool { progress >= 0.995 }
    var percent: Int { min(99, Int((progress * 100).rounded(.down))) }
}

enum ShelfFilter: String, CaseIterable, Identifiable, Hashable {
    case recent, all, making
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recent: return "最近閱讀"
        case .all: return "全部書籍"
        case .making: return "製書與翻譯"
        }
    }
    var symbol: String {
        switch self {
        case .recent: return "clock"
        case .all: return "books.vertical"
        case .making: return "gearshape.2"
        }
    }
}

enum ShelfSort: String, CaseIterable, Identifiable, Codable {
    case recent, title, author, added
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recent: return "最近閱讀"
        case .title: return "書名"
        case .author: return "作者"
        case .added: return "加入日期"
        }
    }
}

/// 書庫存放的位置（SPEC 第 4 節）
struct LibraryPaths {
    /// 書庫資料夾，預設 ~/Documents/Inkback
    let library: URL
    /// ~/Library/Application Support/Inkback
    let support: URL
    /// ~/Library/Caches/Inkback
    let caches: URL

    var books: URL { library.appendingPathComponent("Books", isDirectory: true) }
    /// 製書的工作資料夾
    var projects: URL { library.appendingPathComponent("Projects", isDirectory: true) }
    /// 用 AI 翻譯的工作資料夾
    var translations: URL { library.appendingPathComponent("Translations", isDirectory: true) }
    /// 書籤、螢光筆、筆記；從書庫移除書時保留
    func notes(_ id: String) -> URL { library.appendingPathComponent("Notes/\(id).json") }
    var settings: URL { library.appendingPathComponent("settings.json") }
    var libraryJSON: URL { support.appendingPathComponent("library.json") }
    var covers: URL { support.appendingPathComponent("Covers", isDirectory: true) }

    func epub(_ id: String) -> URL { books.appendingPathComponent("\(id).epub") }
    func pdf(_ id: String) -> URL { books.appendingPathComponent("\(id).pdf") }
    /// 書檔
    func file(_ b: BookRecord) -> URL { b.isPDF ? pdf(b.id) : epub(b.id) }
    func cover(_ id: String) -> URL { covers.appendingPathComponent(id) }
    func cache(_ id: String) -> URL { caches.appendingPathComponent("Books/\(id)", isDirectory: true) }

    static func standard() -> LibraryPaths {
        let fm = FileManager.default
        if let root = LaunchOptions.selfTestOutput {
            // 自動測試：全部放在輸出資料夾裡，不碰使用者的書庫
            let base = root.appendingPathComponent("library-data", isDirectory: true)
            return LibraryPaths(library: base.appendingPathComponent("Inkback"),
                                support: base.appendingPathComponent("Support"),
                                caches: base.appendingPathComponent("Caches"))
        }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return LibraryPaths(library: docs.appendingPathComponent("Inkback", isDirectory: true),
                            support: support.appendingPathComponent("Inkback", isDirectory: true),
                            caches: caches.appendingPathComponent("Inkback", isDirectory: true))
    }
}

/// 啟動參數
enum LaunchOptions {
    /// `--self-test <資料夾>`：自動測試模式
    static let selfTestOutput: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--self-test"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true).standardizedFileURL
    }()
}

/// library.json 的內容
private struct LibraryFile: Codable {
    var version = 1
    var books: [BookRecord] = []
    /// 已經放過第幾版的範例書（刪掉範例書後不要再自動放回來）
    var samplesVersion = 0
    var sort: ShelfSort = .recent
}

/// 匯入一本書的結果（在背景執行緒產生）
private struct ImportedBook: Sendable {
    var id: String
    var title: String
    var author: String
    var vertical: Bool
    var hasCover: Bool
    var alreadyThere: Bool
    var content = ReaderContent.epub
}

/// 加入或做好一本書之後，書架下緣的一句話
struct ShelfNotice: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var bookID: String?
    /// PDF：順便問要不要轉成文字書
    var canConvert = false
}

/// 書庫：書架上的書、閱讀進度、閱讀外觀與翻頁設定
@MainActor
@Observable
final class LibraryStore {
    static let shared = LibraryStore()
    static let samplesVersion = 1

    let paths: LibraryPaths
    private(set) var books: [BookRecord] = []
    private(set) var appearance = ReaderAppearance()
    private(set) var turnSettings = PageTurnSettings()
    private(set) var isImporting = false
    private(set) var sort: ShelfSort = .recent
    /// 匯入失敗等要顯示給使用者的訊息
    var alertMessage: String?
    var notice: ShelfNotice?
    /// 封面圖的快取，避免捲動書架時一直讀檔
    @ObservationIgnored private var coverCache: [String: NSImage] = [:]
    @ObservationIgnored private var samplesVersionDone = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var settingsTask: Task<Void, Never>?
    @ObservationIgnored private var directionTasks: [String: Task<Void, Never>] = [:]

    private init() {
        paths = LibraryPaths.standard()
        load()
        loadSettings()
    }

    // MARK: - 讀寫

    private func load() {
        let fm = FileManager.default
        for dir in [paths.books, paths.support, paths.covers, paths.caches] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        guard let data = try? Data(contentsOf: paths.libraryJSON) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let file = try decoder.decode(LibraryFile.self, from: data)
            // 書檔被刪掉的就不顯示
            books = file.books.filter { fm.fileExists(atPath: paths.file($0).path) }
            samplesVersionDone = file.samplesVersion
            sort = file.sort
        } catch {
            // 讀不懂就先備份，免得被覆蓋
            let backup = paths.support.appendingPathComponent("library-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.copyItem(at: paths.libraryJSON, to: backup)
            NSLog("Inkback：library.json 無法讀取，已備份到 \(backup.path)：\(error)")
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        var file = LibraryFile()
        file.books = books
        file.samplesVersion = samplesVersionDone
        file.sort = sort
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(file)
            try FileManager.default.createDirectory(at: paths.support, withIntermediateDirectories: true)
            try data.write(to: paths.libraryJSON, options: .atomic)
        } catch {
            NSLog("Inkback：無法寫入 library.json：\(error)")
        }
    }

    // MARK: - 設定（<書庫>/settings.json 的 reader 段落）

    private func loadSettings() {
        guard let data = try? Data(contentsOf: paths.settings),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reader = root["reader"] as? [String: Any] else { return }
        if let a = reader["appearance"], let d = try? JSONSerialization.data(withJSONObject: a),
           let value = try? JSONDecoder().decode(ReaderAppearance.self, from: d) {
            appearance = value
        }
        if let text = String(data: data, encoding: .utf8), let value = try? PageTurnSettings.parse(text) {
            turnSettings = value
        }
    }

    private func scheduleSettingsSave() {
        settingsTask?.cancel()
        settingsTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveSettingsNow()
        }
    }

    /// 只改 reader 段落，其他設定（製書用的）原樣保留
    func saveSettingsNow() {
        settingsTask?.cancel()
        settingsTask = nil
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: paths.settings),
           let old = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = old
        }
        var reader = root["reader"] as? [String: Any] ?? [:]
        if let d = try? JSONEncoder().encode(appearance), let obj = try? JSONSerialization.jsonObject(with: d) {
            reader["appearance"] = obj
        }
        if let d = turnSettings.json().data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) {
            var turn = obj as? [String: Any] ?? [:]
            if let old = reader["pageTurn"] as? [String: Any], let style = old["style"] { turn["style"] = style }
            reader["pageTurn"] = turn
        }
        root["reader"] = reader
        do {
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: paths.library, withIntermediateDirectories: true)
            try data.write(to: paths.settings, options: .atomic)
        } catch {
            NSLog("Inkback：無法寫入 settings.json：\(error)")
        }
    }

    func setAppearance(_ a: ReaderAppearance) {
        guard a != appearance else { return }
        appearance = a
        scheduleSettingsSave()
    }

    func setTurnSettings(_ s: PageTurnSettings) {
        guard s != turnSettings else { return }
        turnSettings = s
        scheduleSettingsSave()
    }

    // MARK: - 書架

    func book(_ id: String) -> BookRecord? { books.first { $0.id == id } }

    func setSort(_ value: ShelfSort) {
        guard value != sort else { return }
        sort = value
        scheduleSave()
    }

    func sortedBooks(filter: ShelfFilter, query: String) -> [BookRecord] {
        var list: [BookRecord]
        switch filter {
        case .making: return []
        case .recent: list = books.filter { $0.lastOpened != nil }
        case .all: list = books
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { ($0.title + " " + $0.author).lowercased().contains(q) }
        }
        let key = filter == .recent ? .recent : sort
        let locale = Locale(identifier: "zh-Hant-TW")
        func text(_ a: String, _ b: String) -> Bool {
            a.compare(b, options: [.caseInsensitive, .numeric], range: nil, locale: locale) == .orderedAscending
        }
        switch key {
        case .recent:
            list.sort { ($0.lastOpened ?? .distantPast, $0.added) > ($1.lastOpened ?? .distantPast, $1.added) }
        case .title:
            list.sort { text($0.title, $1.title) }
        case .author:
            list.sort { $0.author == $1.author ? text($0.title, $1.title) : text($0.author, $1.author) }
        case .added:
            list.sort { $0.added > $1.added }
        }
        return list
    }

    func count(_ filter: ShelfFilter) -> Int {
        switch filter {
        case .recent: return books.filter { $0.lastOpened != nil }.count
        case .all: return books.count
        case .making: return MakingStore.shared.activeCount + TranslateStore.shared.activeCount
        }
    }

    func cover(for id: String) -> NSImage? {
        if let img = coverCache[id] { return img }
        guard let img = NSImage(contentsOf: paths.cover(id)) else { return nil }
        coverCache[id] = img
        return img
    }

    // MARK: - 閱讀進度

    func markOpened(_ id: String) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].lastOpened = Date()
        scheduleSave()
    }

    func updatePosition(_ id: String, position: BookPosition, progress: Double) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        if books[i].position == position, abs(books[i].progress - progress) < 0.0001 { return }
        books[i].position = position
        books[i].progress = min(max(progress, 0), 1)
        books[i].lastOpened = Date()
        scheduleSave()
    }

    // MARK: - 匯入與移除

    /// 第一次打開時放入範例書
    func installSamplesIfNeeded() async {
        guard samplesVersionDone < Self.samplesVersion else { return }
        let samples = SampleBooks.all()
        var failed: [String] = []
        for sample in samples {
            do {
                _ = try await importData(sample.data, displayName: sample.fileName, isSample: true)
            } catch {
                failed.append("\(sample.title)：\(error.localizedDescription)")
            }
        }
        samplesVersionDone = Self.samplesVersion
        saveNow()
        if !failed.isEmpty { NSLog("Inkback：範例書加入失敗：\(failed)") }
    }

    /// 拖進來或選取的檔案、資料夾：EPUB 和 PDF 都直接放上書架。convert 是 true（拖到「製書」頁）時，PDF 拿去轉成文字書。
    @discardableResult
    func addFiles(_ urls: [URL], convert: Bool = false) async -> [String] {
        let found = await Task.detached(priority: .userInitiated) { FileCollector(urls) }.value
        if found.isEmpty, !urls.isEmpty { alertMessage = "資料夾裡沒有找到 EPUB 或 PDF。" }
        var ids: [String] = []
        if !found.pdfs.isEmpty {
            if convert { await MakingStore.shared.propose(found.pdfs) } else { ids += await importPDFs(found.pdfs) }
        }
        if !found.books.isEmpty { ids += await importBooks(found.books) }
        return ids
    }

    /// PDF 直接放上書架來讀，不辨識文字
    @discardableResult
    func importPDFs(_ urls: [URL]) async -> [String] {
        isImporting = true
        defer { isImporting = false }
        var ids: [String] = [], errors: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do { ids.append(try await importPDF(url)) } catch {
                errors.append("「\(url.lastPathComponent)」：\(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { alertMessage = "下列檔案無法加入書庫：\n\n" + errors.joined(separator: "\n") }
        if let id = ids.last, let b = book(id) {
            notice = ids.count == 1 ? ShelfNotice(text: "《\(b.title)》已放上書架", bookID: id, canConvert: true)
                : ShelfNotice(text: "\(ids.count) 份 PDF 已放上書架")
        }
        return ids
    }

    private func importPDF(_ url: URL) async throws -> String {
        let paths = self.paths, existing = Set(books.map(\.id))
        let result = try await Task.detached(priority: .userInitiated) { () throws -> ImportedBook in
            let id = BookFiles.fingerprint(try Data(contentsOf: url, options: .mappedIfSafe))
            if existing.contains(id) { return ImportedBook(id: id, title: "", author: "", vertical: false, hasCover: false, alreadyThere: true) }
            let pdf = try PDFBook(url: url)
            let fm = FileManager.default
            try fm.createDirectory(at: paths.books, withIntermediateDirectories: true)
            let target = paths.pdf(id)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: url, to: target)
            var hasCover = false
            if let image = pdf.cover(), let png = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
                try? fm.createDirectory(at: paths.covers, withIntermediateDirectories: true)
                hasCover = (try? png.write(to: paths.cover(id), options: .atomic)) != nil
            }
            // 掃描軟體常把檔名或「untitled」寫進 PDF 的書名，檔名通常比較準
            let title = pdf.title.flatMap { t in t.contains(where: TextCleaner.isCJK) ? t : nil } ?? url.deletingPathExtension().lastPathComponent
            return ImportedBook(id: id, title: title, author: pdf.author ?? "", vertical: false, hasCover: hasCover, alreadyThere: false, content: .pdf)
        }.value
        if result.alreadyThere || books.contains(where: { $0.id == result.id }) { return result.id }
        var record = BookRecord(id: result.id, title: result.title, author: result.author, added: Date())
        record.hasCover = result.hasCover
        record.content = .pdf
        record.pageOptions = PageBookOptions()
        books.append(record)
        saveNow()
        findDirection(result.id)
        return result.id
    }

    /// 在背景看幾頁：直排的書改成由右往左翻
    private func findDirection(_ id: String) {
        let url = paths.pdf(id)
        directionTasks[id] = Task {
            let vertical = await Task.detached(priority: .utility) { () -> Bool in
                guard let pages = try? PDFPages(url: url), pages.pageCount > 0 else { return false }
                return BookMaker.orientation(of: pages, pages: 1 ... pages.pageCount) == .vertical
            }.value
            directionTasks[id] = nil
            // 使用者已經自己改過就不動
            guard vertical, let i = books.firstIndex(where: { $0.id == id }), books[i].pageOptions == PageBookOptions() else { return }
            books[i].pageOptions?.rightToLeft = true
            books[i].vertical = true
            scheduleSave()
        }
    }

    /// 等方向判斷完（自動測試用）
    func waitForDirection(_ id: String) async { await directionTasks[id]?.value }

    func setPageOptions(_ id: String, _ o: PageBookOptions) {
        guard let i = books.firstIndex(where: { $0.id == id }), books[i].pageOptions != o else { return }
        books[i].pageOptions = o
        scheduleSave()
    }

    /// 翻譯好的書放上書架，從原書讀到的地方開始
    func addTranslation(_ t: TranslatedBook, of source: String, note: String?, sameLength: Bool) async throws -> String {
        let id = try await importData(t.epub, displayName: t.title, isSample: false)
        guard let i = books.firstIndex(where: { $0.id == id }) else { return id }
        books[i].note = note
        if let old = book(source), let p = old.position {
            // 簡繁互換字數不變，可以停在同一個字；翻成別的語言只能回到同一章
            books[i].position = sameLength ? p : BookPosition(spine: p.spine, offset: 0, fraction: 0)
            books[i].progress = sameLength ? old.progress : 0
        }
        scheduleSave()
        return id
    }

    // MARK: - 匯出

    /// 匯出書檔；回傳存到哪裡，取消是 nil
    @discardableResult
    func export(_ id: String) -> URL? {
        guard let b = book(id) else { return nil }
        let panel = NSSavePanel()
        panel.title = "匯出"
        panel.prompt = "匯出"
        panel.message = b.isPDF ? "把這份 PDF 另存一份" : "把這本書存成 EPUB，可以放進 Apple「書籍」、傳到手機或其他閱讀器"
        panel.nameFieldStringValue = Self.fileName(b)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return nil }
        do {
            try copyFile(id, to: target)
            notice = ShelfNotice(text: "已匯出「\(target.lastPathComponent)」")
            return target
        } catch {
            alertMessage = "無法匯出：\(error.localizedDescription)"
            return nil
        }
    }

    /// 書名當檔名；檔名不能有的字換掉
    static func fileName(_ b: BookRecord) -> String {
        let name = b.title.replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
        return (name.hasPrefix(".") ? "_" + name : name) + (b.isPDF ? ".pdf" : ".epub")
    }

    func copyFile(_ id: String, to target: URL) throws {
        guard let b = book(id) else { throw CocoaError(.fileNoSuchFile) }
        try Data(contentsOf: paths.file(b), options: .mappedIfSafe).write(to: target, options: .atomic)
    }

    /// 製書完成的 EPUB 放上書架；重新輸出時換掉舊的那本
    func addMadeBook(_ data: Data, name: String, replacing old: String?) async throws -> String {
        let id = try await importData(data, displayName: name, isSample: false)
        guard let old, old != id else { return id }
        // 修正錯字後重新產生：閱讀進度、書籤、螢光筆換算到新的內容，接到新的檔案上
        let from = paths.epub(old), to = paths.epub(id)
        let mover = await Task.detached(priority: .userInitiated) { () -> BookMover? in
            guard let a = try? BookTexts(epub: from), let b = try? BookTexts(epub: to) else { return nil }
            return BookMover(from: a, to: b)
        }.value
        // 換算要一點時間，這段時間使用者可能又翻了頁、畫了螢光筆：用現在的
        let oldNotes = notes(old)
        let moved = mover.map { oldNotes.moved(by: $0) } ?? oldNotes
        if !moved.isEmpty { saveNotes(moved, for: id) }
        if let before = book(old), let i = books.firstIndex(where: { $0.id == id }) {
            var position = before.position
            if let p = position, let m = mover?.move(spine: p.spine, offset: p.offset) {
                position = BookPosition(spine: m.spine, offset: m.offset, fraction: p.fraction)
            }
            books[i].position = position
            books[i].progress = before.progress
            books[i].lastOpened = before.lastOpened
            books[i].added = before.added
        }
        if moved.isEmpty || FileManager.default.fileExists(atPath: paths.notes(id).path) {
            try? FileManager.default.removeItem(at: paths.notes(old))
        }
        remove(old)
        NotificationCenter.default.post(name: .inkbackBookReplaced, object: BookReplacement(old: old, new: id))
        return id
    }

    // MARK: - 筆記

    func notes(_ id: String) -> ReadingNotes {
        do { return try ReadingNotes.load(paths.notes(id)) } catch {
            // 讀不懂就先備份，免得被覆蓋
            let backup = paths.notes("\(id)-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.copyItem(at: paths.notes(id), to: backup)
            NSLog("Inkback：筆記無法讀取，已備份到 \(backup.path)：\(error)")
            return ReadingNotes()
        }
    }

    func saveNotes(_ notes: ReadingNotes, for id: String) {
        do { try notes.save(paths.notes(id)) } catch {
            alertMessage = "筆記沒有存起來：\(error.localizedDescription)"
        }
    }

    /// 匯入 EPUB（檔案或資料夾）。回傳成功加入（或原本就在書架上）的書 ID。
    @discardableResult
    func importBooks(_ urls: [URL]) async -> [String] {
        isImporting = true
        defer { isImporting = false }
        var ids: [String] = []
        var errors: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let name = url.lastPathComponent
            do {
                let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        return try BookFiles.pack(directory: url)
                    }
                    return try Data(contentsOf: url)
                }.value
                ids.append(try await importData(data, displayName: name, isSample: false))
            } catch {
                errors.append("「\(name)」：\(error.localizedDescription)")
            }
        }
        if !errors.isEmpty {
            alertMessage = "下列檔案無法加入書庫：\n\n" + errors.joined(separator: "\n")
        }
        return ids
    }

    private func importData(_ data: Data, displayName: String, isSample: Bool) async throws -> String {
        let paths = self.paths
        let existing = Set(books.map(\.id))
        let result = try await Task.detached(priority: .userInitiated) { () throws -> ImportedBook in
            let id = BookFiles.fingerprint(data)
            if existing.contains(id) {
                return ImportedBook(id: id, title: "", author: "", vertical: false, hasCover: false, alreadyThere: true)
            }
            let archive: ZipArchive
            do { archive = try ZipArchive(data: data) } catch { throw EPUBError.notEPUB(error.localizedDescription) }
            let book = try EPUBParser.parse(archive)
            let fm = FileManager.default
            try fm.createDirectory(at: paths.books, withIntermediateDirectories: true)
            try data.write(to: paths.epub(id), options: .atomic)
            var hasCover = false
            if let cover = book.coverPath, let img = try? archive.data(at: cover), !img.isEmpty {
                try? fm.createDirectory(at: paths.covers, withIntermediateDirectories: true)
                hasCover = (try? img.write(to: paths.cover(id), options: .atomic)) != nil
            }
            var title = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = (displayName as NSString).deletingPathExtension }
            return ImportedBook(id: id, title: title, author: book.author, vertical: book.hasVerticalWriting,
                                hasCover: hasCover, alreadyThere: false)
        }.value
        if result.alreadyThere || books.contains(where: { $0.id == result.id }) { return result.id }
        var record = BookRecord(id: result.id, title: result.title, author: result.author, added: Date())
        record.vertical = result.vertical
        record.hasCover = result.hasCover
        record.isSample = isSample
        books.append(record)
        saveNow()
        return result.id
    }

    func remove(_ id: String) {
        let fm = FileManager.default
        if let b = book(id) { try? fm.removeItem(at: paths.file(b)) }
        try? fm.removeItem(at: paths.cover(id))
        try? fm.removeItem(at: paths.cache(id))
        coverCache[id] = nil
        books.removeAll { $0.id == id }
        saveNow()
    }
}
