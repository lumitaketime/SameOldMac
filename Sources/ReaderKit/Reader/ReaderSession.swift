import AppKit
import Observation
import InkbackCore

/// 閱讀視窗的側邊面板
public enum ReaderPanel: Sendable { case toc, notes, search }

/// 打開的是哪一種書
public enum ReaderContent: String, Codable, Sendable { case epub, pdf }

/// 一個閱讀視窗的狀態，給 SwiftUI 介面用：書、外觀、頁碼、工具列顯示與否。
@MainActor
@Observable
public final class ReaderSession {
    public private(set) var bookID: String
    /// EPUB 或 PDF 檔案
    public private(set) var epubURL: URL
    public private(set) var cacheURL: URL
    public let content: ReaderContent
    public let readerView: ReaderView
    /// PDF：往哪邊翻、封面是不是自己一頁
    public private(set) var pageOptions: PageBookOptions
    /// PDF 沒有文字層（掃描的圖片），不能搜尋
    public private(set) var hasNoText = false

    public private(set) var book: EPUBBook?
    public private(set) var errorMessage: String?
    public private(set) var isLoading = true
    public private(set) var state: ReaderPageState?
    public private(set) var appearance: ReaderAppearance
    public private(set) var systemIsDark = false
    public private(set) var chromeVisible = true
    /// 打開中的側邊面板：目錄、筆記或搜尋
    public private(set) var panel: ReaderPanel?
    /// 書籤、螢光筆、筆記
    public private(set) var notes = ReadingNotes()
    /// 剛選取的文字，或點到的螢光筆；有值時跳出選單
    public private(set) var selection: ReaderSelection?
    public private(set) var searchResult: SearchResult?
    public private(set) var isSearching = false
    /// 跳到第幾筆搜尋結果；nil 是沒有在逐筆看
    public private(set) var findIndex: Int?
    /// 按「搜尋」帶進搜尋欄的字
    public var searchQuery = ""
    public private(set) var pointerNearBottom = false
    /// PDF 正在放大：書頁會蓋到視窗邊緣
    public private(set) var isZoomed = false
    /// Aa 彈出視窗打開時，工具列不要自己藏起來
    public private(set) var chromeLocked = false

    @ObservationIgnored public var onPositionChange: ((BookPosition, Double) -> Void)?
    @ObservationIgnored public var onAppearanceChange: ((ReaderAppearance) -> Void)?
    @ObservationIgnored public var onNotesChange: ((ReadingNotes) -> Void)?
    @ObservationIgnored public var onPageOptionsChange: ((PageBookOptions) -> Void)?
    @ObservationIgnored private var pdf: PDFBook?
    @ObservationIgnored private var outline: [PageBook.OutlineItem] = []
    @ObservationIgnored private let givenTitle: String
    @ObservationIgnored private let givenAuthor: String
    /// 全書的文字，搜尋和筆記用
    @ObservationIgnored public private(set) var texts: BookTexts?
    /// 正在跳到別的地方，state 還是跳之前的
    @ObservationIgnored private var isJumping = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private let initialPosition: BookPosition?

    /// title、author 給 PDF 用（EPUB 讀檔案裡寫的）
    public init(bookID: String, epubURL: URL, cacheURL: URL, content: ReaderContent = .epub, title: String = "", author: String = "",
                pageOptions: PageBookOptions = PageBookOptions(), position: BookPosition?, notes: ReadingNotes = ReadingNotes(),
                appearance: ReaderAppearance, turnSettings: PageTurnSettings) {
        self.content = content
        self.pageOptions = pageOptions
        givenTitle = title
        givenAuthor = author
        self.bookID = bookID
        self.epubURL = epubURL
        self.cacheURL = cacheURL
        self.initialPosition = position
        self.notes = notes
        self.appearance = appearance
        let view = ReaderView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.turnSettings = turnSettings
        self.readerView = view
        view.delegate = self
    }

    // MARK: - 打開

    public func open() async {
        isLoading = true
        errorMessage = nil
        let epub = epubURL, cache = cacheURL
        if isPDF { await openPDF(); return }
        do {
            let book = try await Task.detached(priority: .userInitiated) { () throws -> EPUBBook in
                try BookFiles.extract(epub: epub, to: cache)
                return try EPUBParser.parse(DirectorySource(root: cache))
            }.value
            self.book = book
            texts = BookTexts(book: book, root: cache)
            readerView.setNotes(notes, find: nil)
            readerView.setAppearance(appearance, theme: theme)
            readerView.open(book: book, root: cache, position: initialPosition)
            showChrome(autoHide: true)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func openPDF() async {
        let url = epubURL
        do {
            let (pdf, outline) = try await Task.detached(priority: .userInitiated) { () throws -> (PDFBook, [PageBook.OutlineItem]) in
                let p = try PDFBook(url: url)
                return (p, p.outline())
            }.value
            self.pdf = pdf
            self.outline = outline
            readerView.setNotes(notes, find: nil)
            readerView.setAppearance(appearance, theme: theme)
            showPDF(pdf, position: initialPosition)
            showChrome(autoHide: true)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func showPDF(_ pdf: PDFBook, position: BookPosition?) {
        let b = PageBook.book(title: givenTitle.isEmpty ? pdf.title ?? "" : givenTitle, author: givenAuthor, outline: outline,
                              rightToLeft: pageOptions.rightToLeft)
        book = b
        readerView.open(images: pdf, book: b, firstPageAlone: pageOptions.firstPageAlone, position: position)
    }

    /// 改翻頁方向、封面要不要自己一頁
    public func setPageOptions(_ o: PageBookOptions) {
        guard o != pageOptions else { return }
        pageOptions = o
        if let pdf { showPDF(pdf, position: state?.position) }
        onPageOptionsChange?(o)
    }

    public var isPDF: Bool { content == .pdf }

    /// 這本書重新做過（改了錯字）：換到新的檔案，停在同一個地方。position 與 notes 已經換算到新的內容。
    public func replace(bookID: String, epubURL: URL, cacheURL: URL, position: BookPosition?, notes: ReadingNotes) async {
        (self.bookID, self.epubURL, self.cacheURL) = (bookID, epubURL, cacheURL)
        do {
            let book = try await Task.detached(priority: .userInitiated) { () throws -> EPUBBook in
                try BookFiles.extract(epub: epubURL, to: cacheURL)
                return try EPUBParser.parse(DirectorySource(root: cacheURL))
            }.value
            guard self.bookID == bookID else { return }
            self.book = book
            self.notes = notes
            texts = BookTexts(book: book, root: cacheURL)
            closeFind()
            searchResult = nil
            readerView.setNotes(notes, find: nil)
            readerView.reopen(book: book, root: cacheURL, position: position ?? state?.position ?? BookPosition(spine: 0, offset: 0, fraction: 0))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 顯示用

    public var title: String { book?.title ?? "" }
    public var author: String { book?.author ?? "" }
    public var toc: [TOCEntry] { book?.toc ?? [] }
    public var theme: ReaderTheme { appearance.effectiveTheme(systemIsDark: systemIsDark) }
    public var globalPage: Int? { state?.globalPage }
    public var totalPages: Int? { state?.totalPages }

    /// 目前所在的目錄項目：章節在目前這章之前（含）的最後一項；同一章有好幾項時取第一項
    public var currentTOCEntry: TOCEntry? { state.flatMap { tocEntry(spine: $0.spine, offset: max($0.endOffset - 1, 0)) } }

    private func tocEntry(spine: Int, offset: Int) -> TOCEntry? {
        var best: TOCEntry?
        if isPDF {
            // 目錄項目記的是頁碼：這一頁之前（含）的最後一項
            var at = -1
            for e in toc {
                if let p = PageBook.page(fragment: e.fragment), p <= offset, p > at { (best, at) = (e, p) }
            }
            return best
        }
        for e in toc {
            guard let s = e.spineIndex, s <= spine else { continue }
            if best == nil || s > (best?.spineIndex ?? -1) { best = e }
        }
        return best
    }

    public var chapterTitle: String { currentTOCEntry?.title ?? "" }
    public func chapterTitle(spine: Int, offset: Int = 0) -> String { tocEntry(spine: spine, offset: offset)?.title ?? "" }
    public var tocVisible: Bool { panel == .toc }

    public var pageLabel: String {
        guard let s = state else { return "" }
        if let g = s.globalPage, let t = s.totalPages {
            return s.pagesShown == 2 ? "第 \(g)–\(g + 1) 頁，共 \(t) 頁" : "第 \(g) 頁，共 \(t) 頁"
        }
        return s.pagesShown == 2 ? "本章第 \(s.pageInChapter + 1)–\(s.pageInChapter + 2) 頁" : "本章第 \(s.pageInChapter + 1) 頁"
    }

    public var remainingLabel: String {
        guard let s = state else { return "" }
        let left = s.pagesInChapter - (s.pageInChapter + s.pagesShown)
        if s.isAtEnd { return "全書最後一頁" }
        if isPDF { return "還剩 \(left) 頁" }
        return left > 0 ? "本章還剩 \(left) 頁" : "本章最後一頁"
    }

    // MARK: - 操作

    public func turn(_ dir: TurnDirection) { readerView.turn(dir) }

    public func go(to entry: TOCEntry) { readerView.go(to: entry) }

    public func go(toGlobalPage page: Int) { readerView.go(toGlobalPage: page) }

    public func setAppearance(_ a: ReaderAppearance) {
        guard a != appearance else { return }
        appearance = a
        readerView.setAppearance(a, theme: theme)
        onAppearanceChange?(a)
    }

    public func biggerFont() {
        guard appearance.canGrow else { return }
        var a = appearance
        a.fontSizeIndex += 1
        setAppearance(a)
    }

    public func smallerFont() {
        guard appearance.canShrink else { return }
        var a = appearance
        a.fontSizeIndex -= 1
        setAppearance(a)
    }

    /// ⌘＋：EPUB 放大文字，PDF 放大書頁
    public func zoomIn() { if isPDF { readerView.zoom(by: 1.3) } else { biggerFont() } }
    public func zoomOut() { if isPDF { readerView.zoom(by: 1 / 1.3) } else { smallerFont() } }
    public func zoomReset() { readerView.endZoom() }

    public func setSystemDark(_ dark: Bool) {
        guard dark != systemIsDark else { return }
        systemIsDark = dark
        readerView.setAppearance(appearance, theme: theme)
    }

    public func setTurnSettings(_ s: PageTurnSettings) {
        readerView.turnSettings = s
    }

    /// 打開或關掉側邊面板。面板打開時方向鍵和捲動交給面板。
    public func setPanel(_ p: ReaderPanel?) {
        panel = p
        selection = nil
        readerView.keyboardEnabled = p == nil
        showChrome(autoHide: p == nil)
    }

    public func toggle(_ p: ReaderPanel) { setPanel(panel == p ? nil : p) }

    public func showChrome(autoHide: Bool) {
        if !chromeVisible {
            chromeVisible = true
            readerView.setWindowButtonsVisible(true)
        }
        hideTask?.cancel()
        guard autoHide else { return }
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.hideChrome()
        }
    }

    public func hideChrome() {
        guard !chromeLocked, panel == nil, chromeVisible else { return }
        chromeVisible = false
        if pointerNearBottom { pointerNearBottom = false }
        readerView.setWindowButtonsVisible(false)
    }

    public func setChromeLocked(_ locked: Bool) {
        guard locked != chromeLocked else { return }
        chromeLocked = locked
        showChrome(autoHide: !locked)
    }
}

// MARK: - 書籤、螢光筆、筆記

extension ReaderSession {
    private func changeNotes(_ body: (inout ReadingNotes) -> Void) {
        var n = notes
        body(&n)
        guard n != notes else { return }
        notes = n
        redrawMarks()
        onNotesChange?(n)
    }

    private func redrawMarks() { readerView.setNotes(notes, find: currentHit) }

    /// 這個畫面上的書籤
    private var bookmarksHere: [ReadingBookmark] {
        guard let s = state else { return [] }
        return notes.bookmarks(spine: s.spine, s.offsets)
    }

    public var isBookmarked: Bool { !bookmarksHere.isEmpty }

    /// 加上書籤；這個畫面已經有就拿掉
    public func toggleBookmark() {
        guard let s = state else { return }
        let here = bookmarksHere
        if !here.isEmpty {
            changeNotes { $0.removeBookmarks(Set(here.map(\.id))) }
            return
        }
        let offset = s.position.offset
        let excerpt = isPDF ? "第 \(offset + 1) 頁" : texts?.chapter(s.spine)?.excerpt(from: offset) ?? ""
        let chapter = chapterTitle(spine: s.spine, offset: offset)
        changeNotes { $0.add(ReadingBookmark(spine: s.spine, offset: offset, excerpt: excerpt, chapter: chapter)) }
    }

    public func removeBookmark(_ id: String) { changeNotes { $0.removeBookmarks([id]) } }

    /// 畫上（或換）顏色。回傳那一段螢光筆的 id。
    @discardableResult
    public func highlight(_ s: ReaderSelection, _ color: MarkColor) -> String? {
        if let id = s.markID {
            changeNotes { $0.setColor(color, id) }
            return id
        }
        var id: String?
        let chapter = texts?.chapter(s.spine), title = chapterTitle(spine: s.spine)
        changeNotes { n in
            id = n.highlight(spine: s.spine, start: s.start, end: s.end, color: color, chapter: title) { a, b in
                let t = chapter?.text(a, b) ?? ""
                return t.isEmpty ? s.text : t
            }?.id
        }
        return id
    }

    public func setNote(_ text: String, _ id: String) { changeNotes { $0.setNote(text, id) } }
    public func removeHighlight(_ id: String) { changeNotes { $0.removeHighlight(id) } }

    /// 選單裡選好了要做什麼：關掉選單，取消選取
    public func endSelection() {
        selection = nil
        readerView.clearSelection()
    }

    /// 點了別的地方，選單自己關掉
    public func selectionMenuClosed() {
        guard selection != nil else { return }
        selection = nil
        readerView.ignoreTapsBriefly()
    }

    /// 選取的文字，不含注音
    public func text(of s: ReaderSelection) -> String {
        let t = texts?.chapter(s.spine)?.text(s.start, s.end) ?? ""
        return t.isEmpty ? s.text : t
    }

    /// 拷貝用：段落之間換行
    public func copyText(of s: ReaderSelection) -> String {
        let t = texts?.chapter(s.spine)?.text(s.start, s.end, lineBreaks: true) ?? ""
        return t.isEmpty ? s.text : t
    }

    public func lookUp(_ s: ReaderSelection) { readerView.lookUp(text(of: s), at: s.rect) }

    /// 跳到某個位置；已經在畫面上就不動
    public func go(spine: Int, offset: Int) {
        if !isJumping, state?.shows(spine: spine, offset: offset) == true { return }
        isJumping = true
        readerView.go(to: BookPosition(spine: spine, offset: offset, fraction: 0))
    }

    /// 選取的文字在書裡的前後文，用來找回原書的那一行
    public func passage(_ s: ReaderSelection) -> BookPassage {
        let c = texts?.chapter(s.spine)
        return BookPassage(before: c?.text(max(0, s.start - 40), s.start) ?? "", text: c?.text(s.start, s.end) ?? s.text,
                           after: c?.text(s.end, s.end + 40) ?? "", page: s.sourcePage)
    }

    /// 沒有選取文字時：這個畫面開頭的幾個字
    public var currentPassage: BookPassage? {
        guard let s = state, let c = texts?.chapter(s.spine) else { return nil }
        let o = s.position.offset
        return BookPassage(before: c.text(max(0, o - 40), o), text: c.text(o, o + 8), after: c.text(o + 8, o + 40), page: s.sourcePage)
    }
}

// MARK: - 搜尋

extension ReaderSession {
    /// 搜尋全書；打字時一直呼叫，舊的會自動取消
    public func search(_ query: String) {
        searchTask?.cancel()
        let texts = self.texts, pdf = self.pdf
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, texts != nil || pdf != nil else {
            isSearching = false
            searchResult = nil
            closeFind()
            return
        }
        guard query != searchResult?.query else { isSearching = false; return }
        isSearching = true
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> SearchResult? in
                if let texts { return texts.search(query, isCancelled: { Task.isCancelled }) }
                guard let pdf, pdf.hasText() else { return nil }
                return PageBook.search(query, pageCount: pdf.pageCount, isCancelled: { Task.isCancelled }, text: pdf.text(page:))
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.closeFind()
            self.hasNoText = result == nil
            self.searchResult = result ?? SearchResult(query: query)
            self.isSearching = false
        }
    }

    public var currentHit: SearchHit? {
        guard let i = findIndex, let hits = searchResult?.hits, hits.indices.contains(i) else { return nil }
        return hits[i]
    }

    /// 跳到第幾筆，並把那幾個字標出來
    public func showHit(_ i: Int) {
        guard let hits = searchResult?.hits, !hits.isEmpty else { return }
        let index = (i % hits.count + hits.count) % hits.count
        findIndex = index
        redrawMarks()
        go(spine: hits[index].spine, offset: hits[index].start)
    }

    public func nextHit() { showHit((findIndex ?? -1) + 1) }
    public func previousHit() { showHit((findIndex ?? 0) - 1) }

    /// 不再逐筆看：拿掉標示
    public func closeFind() {
        guard findIndex != nil else { return }
        findIndex = nil
        redrawMarks()
    }
}

extension ReaderSession: ReaderViewDelegate {
    public func readerView(_ view: ReaderView, didShow state: ReaderPageState) {
        self.state = state
        isLoading = false
        isJumping = false
        // 翻到別頁了：選單不留在原地
        if let s = selection, !state.shows(spine: s.spine, offset: s.start) { selection = nil }
        guard let book else { return }
        let progress = state.isAtEnd ? 1 : book.progress(spine: state.position.spine, fraction: state.position.fraction)
        onPositionChange?(state.position, progress)
    }

    public func readerViewDidTapCenter(_ view: ReaderView) {
        if chromeVisible { hideChrome() } else { showChrome(autoHide: true) }
    }

    public func readerView(_ view: ReaderView, pointerMovedTo location: CGPoint) {
        let nearBottom = location.y > view.bounds.height - 64
        if nearBottom != pointerNearBottom { pointerNearBottom = nearBottom }
        let nearTop = location.y < 56
        showChrome(autoHide: !(nearTop || nearBottom))
    }

    public func readerView(_ view: ReaderView, changeFontSizeBy delta: Int) {
        if delta > 0 { biggerFont() } else { smallerFont() }
    }

    public func readerView(_ view: ReaderView, didZoom zoomed: Bool) { isZoomed = zoomed }

    public func readerView(_ view: ReaderView, didSelect selection: ReaderSelection) {
        guard panel == nil else { return }
        self.selection = selection
    }

    public func readerView(_ view: ReaderView, didFail message: String) {
        errorMessage = message
        isLoading = false
    }
}
