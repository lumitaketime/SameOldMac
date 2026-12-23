import AppKit
import Observation
import InkbackCore

/// 一個閱讀視窗的狀態，給 SwiftUI 介面用：書、外觀、頁碼、工具列顯示與否。
@MainActor
@Observable
public final class ReaderSession {
    public let bookID: String
    public let epubURL: URL
    public let cacheURL: URL
    public let readerView: ReaderView

    public private(set) var book: EPUBBook?
    public private(set) var errorMessage: String?
    public private(set) var isLoading = true
    public private(set) var state: ReaderPageState?
    public private(set) var appearance: ReaderAppearance
    public private(set) var systemIsDark = false
    public private(set) var chromeVisible = true
    public private(set) var tocVisible = false
    public private(set) var pointerNearBottom = false
    /// Aa 彈出視窗打開時，工具列不要自己藏起來
    public private(set) var chromeLocked = false

    @ObservationIgnored public var onPositionChange: ((BookPosition, Double) -> Void)?
    @ObservationIgnored public var onAppearanceChange: ((ReaderAppearance) -> Void)?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private let initialPosition: BookPosition?

    public init(bookID: String, epubURL: URL, cacheURL: URL, position: BookPosition?,
                appearance: ReaderAppearance, turnSettings: PageTurnSettings) {
        self.bookID = bookID
        self.epubURL = epubURL
        self.cacheURL = cacheURL
        self.initialPosition = position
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
        do {
            let book = try await Task.detached(priority: .userInitiated) { () throws -> EPUBBook in
                try BookFiles.extract(epub: epub, to: cache)
                return try EPUBParser.parse(DirectorySource(root: cache))
            }.value
            self.book = book
            readerView.setAppearance(appearance, theme: theme)
            readerView.open(book: book, root: cache, position: initialPosition)
            showChrome(autoHide: true)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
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
    public var currentTOCEntry: TOCEntry? {
        guard let spine = state?.spine else { return nil }
        var best: TOCEntry?
        for e in toc {
            guard let s = e.spineIndex, s <= spine else { continue }
            if best == nil || s > (best?.spineIndex ?? -1) { best = e }
        }
        return best
    }

    public var chapterTitle: String { currentTOCEntry?.title ?? "" }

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

    public func setSystemDark(_ dark: Bool) {
        guard dark != systemIsDark else { return }
        systemIsDark = dark
        readerView.setAppearance(appearance, theme: theme)
    }

    public func setTurnSettings(_ s: PageTurnSettings) {
        readerView.turnSettings = s
    }

    public func setTOCVisible(_ visible: Bool) {
        tocVisible = visible
        readerView.keyboardEnabled = !visible
        if visible { showChrome(autoHide: false) } else { showChrome(autoHide: true) }
    }

    public func toggleTOC() { setTOCVisible(!tocVisible) }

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
        guard !chromeLocked, !tocVisible, chromeVisible else { return }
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

extension ReaderSession: ReaderViewDelegate {
    public func readerView(_ view: ReaderView, didShow state: ReaderPageState) {
        self.state = state
        isLoading = false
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

    public func readerView(_ view: ReaderView, didFail message: String) {
        errorMessage = message
        isLoading = false
    }
}
