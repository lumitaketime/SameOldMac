import Foundation

/// 製書工作資料夾（<書庫>/Projects/<書ID>/）
public struct MakeProject: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    public var source: URL { root.appendingPathComponent("source.pdf") }
    public var info: URL { root.appendingPathComponent("book.json") }
    public var ocr: URL { root.appendingPathComponent("ocr", isDirectory: true) }
    public var structure: URL { root.appendingPathComponent("structure/book.json") }
    public var output: URL { root.appendingPathComponent("output", isDirectory: true) }
    public var epub: URL { output.appendingPathComponent("book.epub") }
    public var text: URL { output.appendingPathComponent("book.txt") }
    public var markdown: URL { output.appendingPathComponent("book.md") }
    public func ocrPage(_ p: Int) -> URL { ocr.appendingPathComponent(String(format: "%04d.json", p)) }

    /// 書目、選項與狀態
    public struct Info: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Sendable { case waiting, running, paused, failed, done }
        public var version = 1
        public var id: String
        public var sourceName: String
        public var pageCount: Int
        public var options: MakeOptions
        public var orientation: TextOrientation?
        public var status: Status = .waiting
        public var message: String?
        /// 完成後放上書架的書
        public var bookID: String?
        public var created: Date
        public var finished: Date?
        /// 大模型改了幾處
        public var aiMessage: String?
        /// 大模型沒做完的原因；nil 是沒有問題
        public var aiProblem: String?

        public init(id: String, sourceName: String, pageCount: Int, options: MakeOptions, created: Date = Date()) {
            self.id = id; self.sourceName = sourceName; self.pageCount = pageCount
            self.options = options; self.created = created
        }

        /// 要處理的頁（1 起算）
        public var pages: ClosedRange<Int>? {
            let a = max(1, options.firstPage ?? 1), b = min(pageCount, options.lastPage ?? pageCount)
            return a <= b ? a ... b : nil
        }
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func loadInfo() throws -> Info { try Self.decoder().decode(Info.self, from: Data(contentsOf: info)) }

    public func saveInfo(_ i: Info) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.encoder().encode(i).write(to: info, options: .atomic)
    }

    public func loadPage(_ p: Int) -> ScanPage? {
        guard let d = try? Data(contentsOf: ocrPage(p)) else { return nil }
        return try? Self.decoder().decode(ScanPage.self, from: d)
    }

    public func savePage(_ p: ScanPage) throws {
        try FileManager.default.createDirectory(at: ocr, withIntermediateDirectories: true)
        try Self.encoder().encode(p).write(to: ocrPage(p.page), options: .atomic)
    }

    /// 已經辨識好的頁數
    public func finishedPages(_ i: Info) -> Int {
        guard let r = i.pages else { return 0 }
        return r.reduce(0) { $0 + (FileManager.default.fileExists(atPath: ocrPage($1).path) ? 1 : 0) }
    }
}

/// 把一份掃描 PDF 做成書。每頁辨識完就存檔，中斷後可以從斷點續跑。
public final class BookMaker: @unchecked Sendable {
    public let project: MakeProject
    let source: PageSource
    let recognizer: TextRecognizer
    /// 橫排頁放大到一個字大約幾個像素高再辨識
    public var targetCharPixels = 46.0
    private let lock = NSLock()
    private var stopped = false

    public init(project: MakeProject, source: PageSource, recognizer: TextRecognizer) {
        self.project = project
        self.source = source
        self.recognizer = recognizer
    }

    public func cancel() {
        lock.lock(); stopped = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    /// 辨識所有還沒做的頁。progress 回報（做好的頁數、總頁數），可能從別的執行緒呼叫。
    public func recognize(info: inout MakeProject.Info, workers: Int = 2, progress: @escaping @Sendable (Int, Int) -> Void) throws {
        guard let range = info.pages else { throw MakeError.noPages }
        if info.orientation == nil {
            info.orientation = try bookOrientation(range, forced: info.options.direction)
            try project.saveInfo(info)
        }
        let fallback = info.orientation ?? .horizontal
        let forced: TextOrientation? = info.options.direction == .auto ? nil : fallback
        let todo = range.filter { !FileManager.default.fileExists(atPath: project.ocrPage($0).path) }
        let total = range.count
        var done = total - todo.count
        progress(done, total)

        let next = Counter()
        var firstError: Error?
        let state = NSLock()
        DispatchQueue.concurrentPerform(iterations: max(1, min(workers, todo.count))) { _ in
            while !self.isCancelled {
                let i = next.take()
                guard i < todo.count else { return }
                state.lock(); let failed = firstError != nil; state.unlock()
                if failed { return }
                do {
                    try Self.pool {
                        let page = try self.recognizePage(todo[i], fallback: fallback, forced: forced)
                        try self.project.savePage(page)
                    }
                    state.lock(); done += 1; let n = done; state.unlock()
                    progress(n, total)
                } catch {
                    state.lock(); if firstError == nil { firstError = error }; state.unlock()
                }
            }
        }
        if let firstError { throw firstError }
        if isCancelled { throw MakeError.cancelled }
    }

    /// 接成段落與章節，寫出 EPUB、TXT、Markdown。回傳 EPUB 的位置。
    @discardableResult
    public func export(info: MakeProject.Info) throws -> BookStructure {
        guard let range = info.pages else { throw MakeError.noPages }
        let raw = range.compactMap { project.loadPage($0) }
        let patches = project.currentPatches(raw)
        if !patches.isEmpty || FileManager.default.fileExists(atPath: project.patches.path) { try project.savePatches(patches) }
        let pages = raw.map { MakeProject.apply(patches, to: $0) }
        let structure = StructureBuilder(title: info.options.title).build(pages)
        guard structure.characterCount > 0 || structure.chapters.contains(where: { !$0.blocks.isEmpty }) else { throw MakeError.noText }
        let fm = FileManager.default
        try fm.createDirectory(at: project.output, withIntermediateDirectories: true)
        try fm.createDirectory(at: project.structure.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MakeProject.encoder().encode(structure).write(to: project.structure, options: .atomic)
        let exporter = BookExporter(structure: structure, options: info.options, identifier: "urn:inkback:\(info.id)")
        try Data(exporter.text().utf8).write(to: project.text, options: .atomic)
        try Data(exporter.markdown().utf8).write(to: project.markdown, options: .atomic)
        // 只做中間幾頁時，封面還是用整本 PDF 的第一頁
        let cover = source.jpeg(page: 1, rect: [0, 0, 1, 1], maxDimension: 1600)
        let epub = exporter.epub(cover: cover) { page, rect in
            self.source.jpeg(page: page, rect: rect, maxDimension: 2000)
        }
        try epub.write(to: project.epub, options: .atomic)
        return structure
    }

    // MARK: - 一頁

    /// 抽幾頁判斷全書是直排還是橫排
    private func bookOrientation(_ range: ClosedRange<Int>, forced: MakeOptions.Direction) throws -> TextOrientation {
        switch forced {
        case .horizontal: return .horizontal
        case .vertical: return .vertical
        case .auto: break
        }
        let o = Self.orientation(of: source, pages: range) { self.isCancelled }
        if isCancelled { throw MakeError.cancelled }
        return o
    }

    /// 抽幾頁看版面，判斷整本書是橫排還是直排
    public static func orientation(of source: PageSource, pages range: ClosedRange<Int>, isCancelled: () -> Bool = { false }) -> TextOrientation {
        let count = range.count
        let picks = count <= 8 ? Array(range) : (1 ... 8).map { range.lowerBound + count * $0 / 9 }
        var votes = 0
        for p in picks where !isCancelled() {
            pool {
                guard let raw = try? source.grayImage(page: p) else { return }
                let l = LayoutAnalyzer().analyze(Deskew.straighten(raw, degrees: Deskew.angle(raw)))
                if l.orientationIsCertain, l.pictureRatio < 0.4 { votes += l.orientation == .vertical ? 1 : -1 }
            }
        }
        return votes > 0 ? .vertical : .horizontal
    }

    public func recognizePage(_ number: Int, fallback: TextOrientation, forced: TextOrientation?) throws -> ScanPage {
        let t0 = Date()
        let raw = try source.grayImage(page: number)
        let skew = Deskew.angle(raw)
        let image = Deskew.straighten(raw, degrees: skew)
        let prepared = LayoutAnalyzer(fallback: fallback, forced: forced).prepare(image)
        let layout = prepared.layout
        let W = Double(image.width), H = Double(image.height)
        func rel(_ r: PixelRect) -> [Double] {
            [Double(r.x) / W, Double(r.y) / H, Double(r.w) / W, Double(r.h) / H].map { ($0 * 10000).rounded() / 10000 }
        }
        var page = ScanPage(page: number, width: image.width, height: image.height, kind: .text,
                            orientation: layout.orientation, charSize: layout.charSize, lines: [],
                            pictures: layout.pictures.map(rel), seconds: 0)
        if skew != 0 { page.skew = skew }
        defer { page.seconds = Date().timeIntervalSince(t0) }
        if layout.inkRatio < 0.0004 {
            page.kind = .blank
            page.pictures = []
            return page
        }
        if layout.pictureRatio > 0.55 {
            page.kind = .picture
            page.pictures = [[0, 0, 1, 1]]
            return page
        }
        page.lines = layout.orientation == .vertical
            ? try verticalLines(number, prepared: prepared, rel: rel)
            : try horizontalLines(number, prepared: prepared, rel: rel)
        if page.lines.isEmpty {
            page.kind = layout.pictures.isEmpty && layout.inkRatio < 0.004 ? .blank : .picture
            page.pictures = page.kind == .blank ? [] : [[0, 0, 1, 1]]
        }
        page.seconds = (Date().timeIntervalSince(t0) * 100).rounded() / 100
        return page
    }

    /// 橫排：整頁交給文字辨識，再依區塊排順序
    private func horizontalLines(_ number: Int, prepared: LayoutAnalyzer.Prepared, rel: (PixelRect) -> [Double]) throws -> [ScanLine] {
        let layout = prepared.layout
        var image = prepared.clean
        for p in layout.pictures {
            image = image.whitened(p)
        }
        let scale = min(4, max(1, targetCharPixels / layout.charSize))
        let big = image.scaled(by: scale)
        let found = try recognizer.recognize(big, charSize: layout.charSize * scale).map { l -> RecognizedLine in
            RecognizedLine(rect: PixelRect(x: Int(Double(l.rect.x) / scale), y: Int(Double(l.rect.y) / scale),
                                           w: Int(Double(l.rect.w) / scale), h: Int(Double(l.rect.h) / scale)),
                           candidates: l.candidates)
        }
        // 每一行屬於哪個區塊
        var groups: [Int: [RecognizedLine]] = [:]
        for l in found where !l.candidates.isEmpty {
            let cx = Double(l.rect.x) + Double(l.rect.w) / 2, cy = Double(l.rect.y) + Double(l.rect.h) / 2
            let index = layout.blocks.firstIndex { $0.rect.contains(x: cx, y: cy) }
                ?? layout.blocks.indices.min { gap(layout.blocks[$0].rect, cx, cy) < gap(layout.blocks[$1].rect, cx, cy) } ?? 0
            groups[index, default: []].append(l)
        }
        var out: [ScanLine] = []
        for b in groups.keys.sorted() {
            let lines = mergeRows(groups[b] ?? [], charSize: layout.charSize)
            for (i, l) in lines.enumerated() {
                // 外框縮到剛好包住墨，行首縮排才量得準
                let area = l.rect.insetBy(-Int(layout.charSize * 0.2)).intersection(prepared.clean.bounds)
                let tight = prepared.ink.tighten(PixelRect(x: area.x, y: l.rect.y, w: area.w, h: l.rect.h).intersection(prepared.clean.bounds))
                out.append(ScanLine(page: number, block: b, line: i, orientation: .horizontal,
                                    bbox: rel(tight.isEmpty ? l.rect : tight), engine: recognizer.name, candidates: l.candidates))
            }
        }
        return out
    }

    private func gap(_ r: PixelRect, _ x: Double, _ y: Double) -> Double {
        let dx = max(0, max(Double(r.x) - x, x - Double(r.maxX))), dy = max(0, max(Double(r.y) - y, y - Double(r.maxY)))
        return dx * dx + dy * dy
    }

    /// 同一行被拆成幾段時接回來，並由上而下排好
    private func mergeRows(_ lines: [RecognizedLine], charSize: Double) -> [RecognizedLine] {
        var rows: [[RecognizedLine]] = []
        for l in lines.sorted(by: { $0.rect.y + $0.rect.h / 2 < $1.rect.y + $1.rect.h / 2 }) {
            if let last = rows.last, let ref = last.max(by: { $0.rect.h < $1.rect.h }) {
                let overlap = min(l.rect.maxY, ref.rect.maxY) - max(l.rect.y, ref.rect.y)
                let sideways = last.allSatisfy { l.rect.x >= $0.rect.maxX - Int(charSize / 2) || l.rect.maxX <= $0.rect.x + Int(charSize / 2) }
                if Double(overlap) > 0.5 * Double(min(l.rect.h, ref.rect.h)), sideways {
                    rows[rows.count - 1].append(l)
                    continue
                }
            }
            rows.append([l])
        }
        return rows.map { row in
            let sorted = row.sorted { $0.rect.x < $1.rect.x }
            guard sorted.count > 1 else { return sorted[0] }
            var text = "", rect = sorted[0].rect, confidence = 1.0
            for (i, p) in sorted.enumerated() {
                if i > 0, Double(p.rect.x - sorted[i - 1].rect.maxX) > 0.8 * charSize { text += "　" }
                text += p.candidates[0].text
                confidence = min(confidence, p.candidates[0].confidence)
                rect = rect.union(p.rect)
            }
            return RecognizedLine(rect: rect, candidates: [.init(text: text, confidence: confidence)])
        }
    }

    /// 直排：切成單字、橫著拼貼之後辨識，再對回原來的欄
    private func verticalLines(_ number: Int, prepared: LayoutAnalyzer.Prepared, rel: (PixelRect) -> [Double]) throws -> [ScanLine] {
        let vt = VerticalText(prepared: prepared)
        var lines: [(VerticalText.Line, Int)] = []
        for (b, block) in prepared.layout.blocks.enumerated() {
            if block.orientation == .horizontal {
                lines.append((.row(block.rect), b))
            } else {
                for c in vt.columns(in: block.rect) where !c.cells.isEmpty { lines.append((.column(c), b)) }
            }
        }
        var out: [ScanLine] = []
        // 一次拼太多欄，圖會太大；每 24 列一張
        for start in stride(from: 0, to: lines.count, by: 24) {
            let part = Array(lines[start ..< min(lines.count, start + 24)])
            let strip = vt.compose(part.map(\.0))
            let found = try recognizer.recognize(strip.image, charSize: strip.charSize)
            var byLine: [Int: [RecognizedLine]] = [:]
            for l in found where !l.candidates.isEmpty {
                let cy = l.rect.y + l.rect.h / 2
                guard let row = strip.rows.first(where: { $0.range.contains(cy) }) else { continue }
                byLine[row.line, default: []].append(l)
            }
            for (i, item) in part.enumerated() {
                guard let pieces = byLine[i]?.sorted(by: { $0.rect.x < $1.rect.x }), !pieces.isEmpty else { continue }
                let candidates: [ScanLine.Candidate]
                if pieces.count == 1 {
                    candidates = pieces[0].candidates
                } else {
                    candidates = [.init(text: pieces.map { $0.candidates[0].text }.joined(),
                                        confidence: pieces.map { $0.candidates[0].confidence }.min() ?? 0)]
                }
                var isRow = false
                if case .row = item.0 { isRow = true }
                out.append(ScanLine(page: number, block: item.1, line: start + i, orientation: isRow ? .horizontal : .vertical,
                                    bbox: rel(item.0.rect), engine: recognizer.name, candidates: candidates))
            }
        }
        return out
    }

    // MARK: - 小工具

    private static func pool<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    private final class Counter: @unchecked Sendable {
        private var value = 0
        private let lock = NSLock()
        func take() -> Int {
            lock.lock(); defer { lock.unlock() }
            value += 1
            return value - 1
        }
    }
}

extension GrayImage {
    func whitened(_ r: PixelRect) -> GrayImage {
        var out = self
        let c = r.intersection(bounds)
        guard !c.isEmpty else { return out }
        for y in c.y ..< c.maxY {
            for x in c.x ..< c.maxX { out.pixels[y * width + x] = 255 }
        }
        return out
    }
}
