import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import InkbackCore
import ReaderKit

/// 自動測試模式（`Inkback --self-test <資料夾>`）：用範例書打開閱讀器，各種版式拍照、檢查分頁與跳轉，
/// 把圖和報告寫到資料夾。GitHub Actions 會把結果和 DMG 一起放到 Release。
@MainActor
final class SelfTest {
    let output: URL
    private var lines: [String] = []
    private var failures: [String] = []
    private var shotCount = 0

    init(output: URL) {
        self.output = output
    }

    struct Case {
        var name: String
        var size: CGSize
        var layout: LayoutMode
        var theme: ReaderTheme
        var turnStyle: PageTurnStyle
    }

    func run() async -> Int32 {
        let fm = FileManager.default
        ReaderView.ignoresReduceMotion = true
        try? fm.removeItem(at: output.appendingPathComponent("shots"))
        try? fm.createDirectory(at: output.appendingPathComponent("shots"), withIntermediateDirectories: true)
        log("# Inkback 自動測試")
        log("")
        log("- 版本：\(InkbackCore.version)")
        log("- 系統：\(ProcessInfo.processInfo.operatingSystemVersionString)")
        log("- 仿真翻頁（Metal）：\(ReaderView(frame: .zero).supportsCurl ? "可用" : "不可用，改用滑動")")
        log("- 螢幕縮放：\(NSScreen.main?.backingScaleFactor ?? 0)")
        log("")

        let library = LibraryStore.shared
        await library.installSamplesIfNeeded()
        let books = library.books.sorted { $0.title < $1.title }
        if books.count < 3 { fail("範例書只有 \(books.count) 本（應該有 3 本）") }

        let cases = [
            Case(name: "single", size: CGSize(width: 760, height: 980), layout: .single, theme: .white, turnStyle: .curl),
            Case(name: "spread", size: CGSize(width: 1440, height: 900), layout: .spread, theme: .sepia, turnStyle: .slide),
        ]
        for (bi, book) in books.enumerated() {
            for c in cases {
                await runCase(book: book, index: bi, c: c)
            }
        }
        // 夜間＋直排雙頁
        if let vertical = books.first(where: { $0.vertical }) {
            await runCase(book: vertical, index: 9, c: Case(name: "night", size: CGSize(width: 1280, height: 860),
                                                             layout: .auto, theme: .night, turnStyle: .curl))
        }

        await runInterface(books: books)
        for vertical in [false, true] {
            if let book = books.first(where: { $0.vertical == vertical }) { await runNotes(book, vertical ? "v" : "h") }
        }
        await runPDF()
        await runSettings()
        await runTranslate(books: books)
        await runMaking()

        log("")
        if failures.isEmpty {
            log("**結果：全部通過**")
        } else {
            log("**結果：\(failures.count) 項失敗**")
            for f in failures { log("- ❌ \(f)") }
        }
        let report = lines.joined(separator: "\n") + "\n"
        writeReport()
        let summary = failures.isEmpty ? "PASS" : "FAIL\n" + failures.joined(separator: "\n")
        try? summary.write(to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        print(report)
        return 0
    }

    private func runCase(book: BookRecord, index: Int, c: Case) async {
        let tag = "b\(index + 1)-\(c.name)"
        log("## 《\(book.title)》\(c.name)（\(Int(c.size.width))×\(Int(c.size.height))）")
        let library = LibraryStore.shared
        var a = ReaderAppearance()
        a.layout = c.layout
        a.theme = c.theme
        a.autoNight = false
        a.turnStyle = c.turnStyle
        let session = ReaderSession(bookID: book.id, epubURL: library.paths.epub(book.id),
                                    cacheURL: library.paths.cache(book.id), position: nil,
                                    appearance: a, turnSettings: PageTurnSettings())
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: c.size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = book.title
        window.contentView = session.readerView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.close() }
        let view = session.readerView

        await session.open()
        if let e = session.errorMessage { fail("\(tag)：打不開：\(e)"); return }
        guard await waitShown(view, after: 0, timeout: 25) else { fail("\(tag)：25 秒內沒有顯示第一頁"); return }
        _ = await waitUntil(40) { view.pageCountsComplete }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard let first = session.state else { fail("\(tag)：沒有頁面狀態"); return }
        let info = view.currentPageInfo
        log("- 第一頁：章 \(first.spine)、本章 \(first.pagesInChapter) 頁、全書 \(first.totalPages.map(String.init) ?? "（未算完）") 頁、"
            + "直排 \(info?.vertical == true ? "是" : "否")、方向 \(info?.axis ?? "?")、每次顯示 \(first.pagesShown) 頁")
        if first.totalPages == nil { fail("\(tag)：40 秒內沒有算完全書頁數") }
        if book.vertical, info?.vertical != true { fail("\(tag)：直排書沒有偵測成直排") }
        if c.layout == .spread, first.pagesInChapter > 1, first.pagesShown != 2 { fail("\(tag)：雙頁模式只顯示 \(first.pagesShown) 頁") }
        await shot(view, "\(tag)-1-start")

        // 往後翻兩次
        for _ in 0 ..< 2 {
            let serial = view.stateSerial
            session.turn(.next)
            if !(await waitShown(view, after: serial, timeout: 8)) { fail("\(tag)：往後翻頁沒有反應"); break }
        }
        if let s = session.state, s.spine == first.spine, s.pageInChapter <= first.pageInChapter {
            fail("\(tag)：翻了兩頁，章內頁碼沒有前進（\(first.pageInChapter) → \(s.pageInChapter)）")
        }
        await shot(view, "\(tag)-2-next")

        // 仿真翻頁翻到一半的樣子：往後（抓頁角）、往前（抓中間）
        if view.supportsCurl {
            for (name, forward, corner) in [("curl-next", true, true), ("curl-previous", false, false)] {
                if let image = await view.curlPreview(forward: forward, progress: 0.35, cornerDrag: corner) {
                    save(image, "\(tag)-2-\(name)")
                } else {
                    fail("\(tag)：畫不出仿真翻頁（\(name)）")
                }
            }
        }

        // 再往前翻一次
        do {
            let before = session.state
            let serial = view.stateSerial
            session.turn(.previous)
            if await waitShown(view, after: serial, timeout: 8), let b = before, let s = session.state,
               s.spine == b.spine, s.pageInChapter >= b.pageInChapter {
                fail("\(tag)：往前翻頁沒有後退")
            }
        }

        // 目錄跳轉：跳到中間那一項
        let toc = session.toc.filter { $0.spineIndex != nil }
        if !toc.isEmpty {
            let entry = toc[toc.count / 2]
            let serial = view.stateSerial
            session.go(to: entry)
            if await waitShown(view, after: serial, timeout: 10), let s = session.state {
                log("- 目錄跳到「\(entry.title)」：章 \(s.spine) 第 \(s.pageInChapter + 1) 頁")
                if s.spine != entry.spineIndex { fail("\(tag)：目錄跳到「\(entry.title)」卻到了第 \(s.spine) 章") }
                if entry.fragment != nil, s.pageInChapter == 0, s.pagesInChapter > 2 {
                    log("  - 注意：有錨點但停在章首，請看截圖確認")
                }
            } else {
                fail("\(tag)：目錄跳轉沒有反應")
            }
            await shot(view, "\(tag)-3-toc")
        }

        // 往後翻到中段，再放大字級：應該回到同一個字所在的頁
        for _ in 0 ..< 2 {
            let serial = view.stateSerial
            session.turn(.next)
            _ = await waitShown(view, after: serial, timeout: 8)
        }
        if let before = session.state {
            let target = before.position.offset
            let serial = view.stateSerial
            session.biggerFont()
            session.biggerFont()
            if await waitShown(view, after: serial, timeout: 15) {
                _ = await waitUntil(5) { view.isIdle }
                try? await Task.sleep(nanoseconds: 300_000_000)
                let after = session.state
                let start = view.currentPageInfo?.offset ?? -1
                var ok = after?.spine == before.spine && start <= target
                // 下一頁的開頭應該在這個字之後
                if ok, let s = after, !s.isAtEnd {
                    let serial2 = view.stateSerial
                    session.turn(.next)
                    if await waitShown(view, after: serial2, timeout: 8) {
                        let nextStart = view.currentPageInfo?.offset ?? 0
                        let sameChapter = session.state?.spine == before.spine
                        if sameChapter && nextStart <= target { ok = false }
                        let serial3 = view.stateSerial
                        session.turn(.previous)
                        _ = await waitShown(view, after: serial3, timeout: 8)
                    }
                }
                log("- 放大字級：原本第 \(target) 字（章內第 \(before.pageInChapter + 1) 頁）→ 現在章內第 \((after?.pageInChapter ?? -1) + 1) 頁，頁首第 \(start) 字\(ok ? "（同一段）" : "")")
                if !ok { fail("\(tag)：放大字級後沒有回到同一段（第 \(target) 字）") }
                await shot(view, "\(tag)-4-bigger")
            } else {
                fail("\(tag)：放大字級後沒有重新排版")
            }
        }

        // 最後一頁
        if let total = session.totalPages {
            let serial = view.stateSerial
            session.go(toGlobalPage: total)
            if await waitShown(view, after: serial, timeout: 10), let s = session.state {
                if !s.isAtEnd { fail("\(tag)：跳到最後一頁（\(total)）後不是書的結尾") }
                await shot(view, "\(tag)-5-last")
                // 在最後一頁往後翻：不能有反應，也不能當掉
                let serial2 = view.stateSerial
                session.turn(.next)
                if await waitShown(view, after: serial2, timeout: 1.5) { fail("\(tag)：最後一頁還能往後翻") }
            } else {
                fail("\(tag)：跳到最後一頁沒有反應")
            }
        }
        log("")
    }

    // MARK: - 介面（書架、閱讀視窗、目錄、外觀、翻頁動畫）

    private func runInterface(books: [BookRecord]) async {
        log("## 介面")
        let library = LibraryStore.shared
        let system = SystemAppearance.shared
        guard let book = books.first(where: { !$0.vertical }) ?? books.first else { return }

        let shelf = host(LibraryView().environment(library).environment(MakingStore.shared).environment(TranslateStore.shared).environment(system), size: CGSize(width: 1000, height: 640), title: "書庫")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await capture(shelf, "ui-1-library")
        shelf.close()

        // 真的從書庫開一個閱讀視窗
        if WindowOpener.action != nil {
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            WindowOpener.openBook(book.id)
            var opened: NSWindow?
            _ = await waitUntil(10) {
                opened = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 300 }
                return opened != nil
            }
            if let w = opened {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await capture(w, "ui-2-real-window")
                w.close()
            } else {
                fail("從書庫打開書，沒有出現閱讀視窗")
            }
        } else {
            log("- 注意：沒有拿到開視窗的動作，略過實際開窗")
        }

        var a = ReaderAppearance()
        a.layout = .spread
        a.theme = .sepia
        a.autoNight = false
        a.turnStyle = .curl
        var slow = PageTurnSettings()
        slow.autoTurnDuration = 2.4   // 放慢，才拍得到翻到一半
        let session = ReaderSession(bookID: book.id, epubURL: library.paths.epub(book.id),
                                    cacheURL: library.paths.cache(book.id), position: nil,
                                    appearance: a, turnSettings: slow)
        let w = host(ReaderScreen(session: session).environment(library).environment(MakingStore.shared).environment(system),
                     size: CGSize(width: 1000, height: 640), title: book.title)
        session.setAppearance(a)
        await session.open()
        let view = session.readerView
        guard await waitShown(view, after: 0, timeout: 25) else { fail("介面測試：沒有顯示第一頁"); return }
        for _ in 0 ..< 2 {
            let serial = view.stateSerial
            session.turn(.next)
            _ = await waitShown(view, after: serial, timeout: 12)
        }
        session.showChrome(autoHide: false)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await capture(w, "ui-3-reader")

        for (dir, name) in [(TurnDirection.next, "next"), (.previous, "previous")] {
            let serial = view.stateSerial
            session.turn(dir)
            for i in 1 ... 3 {
                try? await Task.sleep(nanoseconds: 450_000_000)
                await capture(w, "ui-4-turn-\(name)-\(i)")
            }
            if !(await waitShown(view, after: serial, timeout: 12)) { fail("介面測試：仿真翻頁沒有翻完（\(name)）") }
        }

        session.setPanel(.toc)
        try? await Task.sleep(nanoseconds: 800_000_000)
        await capture(w, "ui-5-toc")
        session.setPanel(nil)

        // 拉行距、邊界的滑桿：一直變，最後停在同一段
        if let before = session.state {
            let serial = view.stateSerial
            for i in 0 ... 20 {
                var b = a
                (b.lineHeight, b.margin) = (1.8 + Double(i) * 0.037, 0.085 + Double(i) * 0.004)
                session.setAppearance(b)
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            if !(await waitShown(view, after: serial, timeout: 15)) { fail("介面測試：拉滑桿之後沒有重新排版") }
            if session.state?.shows(spine: before.spine, offset: before.position.offset) != true { fail("介面測試：拉滑桿之後沒有停在原來那一段") }
            await capture(w, "ui-3-reader-loose")
            session.setAppearance(a)
        }

        let panel = host(AppearancePanel(session: session).environment(library).environment(system),
                         size: CGSize(width: 340, height: 620), title: "Aa")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(panel, "ui-6-appearance")
        panel.close()
        w.close()
        log("")
    }

    // MARK: - 直接讀 PDF

    private func runPDF() async {
        log("## 直接讀 PDF")
        let library = LibraryStore.shared, making = MakingStore.shared
        guard let sample = SampleScan.make(vertical: true) else { fail("PDF：產生不了範例掃描檔"); return }
        let file = output.appendingPathComponent("論語掃描本.pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        do { try sample.pdf.write(to: file) } catch { fail("PDF：\(error.localizedDescription)"); return }
        let ids = await library.addFiles([file])
        guard let id = ids.first, library.book(id)?.isPDF == true else { fail("PDF：沒有放上書架：\(library.alertMessage ?? "")"); return }
        if !making.drafts.isEmpty || making.batch != nil { fail("PDF：放上書架時還是跳到轉檔") }
        await library.waitForDirection(id)
        guard let book = library.book(id) else { return }
        log("- 《\(book.title)》封面 \(book.hasCover ? "有" : "沒有")，翻頁方向：\(book.pageOptions?.rightToLeft == true ? "往右（直排）" : "往左")")
        if book.title != "論語掃描本" || !book.hasCover { fail("PDF：書名或封面不對（\(book.title)）") }
        if book.pageOptions?.rightToLeft != true { fail("PDF：直排的書沒有改成往右翻") }

        let shelf = host(LibraryView().environment(library).environment(making).environment(TranslateStore.shared).environment(SystemAppearance.shared),
                         size: CGSize(width: 1000, height: 640), title: "書庫")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        await capture(shelf, "ui-50-shelf-pdf")
        shelf.close()
        library.notice = nil

        guard let (session, w) = await openReader(book, size: CGSize(width: 1100, height: 760), layout: .spread) else { return }
        let view = session.readerView
        log("- 共 \(session.totalPages ?? 0) 頁")
        if (session.totalPages ?? 0) < 5 { fail("PDF：頁數不對（\(session.totalPages ?? 0)）") }
        await capture(w, "ui-51-pdf-cover")
        for _ in 0 ..< 2 {
            let serial = view.stateSerial
            session.turn(.next)
            if !(await waitShown(view, after: serial, timeout: 12)) { fail("PDF：往後翻頁沒有反應"); break }
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture(w, "ui-52-pdf-spread")
        if session.state?.pagesShown != 2 { fail("PDF：雙頁只顯示 \(session.state?.pagesShown ?? 0) 頁") }
        if view.supportsCurl {
            for (name, forward) in [("next", true), ("previous", false)] {
                if let image = await view.curlPreview(forward: forward, progress: 0.4, cornerDrag: forward) { save(image, "ui-53-pdf-curl-\(name)") } else { fail("PDF：畫不出仿真翻頁（\(name)）") }
            }
        }
        session.toggleBookmark()
        session.zoomIn()
        session.zoomIn()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if !view.isZoomed { fail("PDF：沒有放大") }
        await capture(w, "ui-54-pdf-zoom")
        session.zoomReset()
        if view.isZoomed { fail("PDF：沒有恢復原來大小") }

        session.searchQuery = "子曰"
        session.setPanel(.search)
        _ = await waitUntil(8) { !session.isSearching && session.searchResult != nil }
        try? await Task.sleep(nanoseconds: 500_000_000)
        if !session.hasNoText { fail("PDF：掃描檔沒有文字，卻沒有說明") }
        await capture(w, "ui-55-pdf-search")
        session.setPanel(nil)

        let before = session.state?.position.offset ?? -1
        var night = session.appearance
        (night.theme, night.layout) = (.night, .single)
        var serial = view.stateSerial
        session.setAppearance(night)
        _ = await waitShown(view, after: serial, timeout: 12)
        try? await Task.sleep(nanoseconds: 600_000_000)
        await capture(w, "ui-56-pdf-night")
        if abs((session.state?.position.offset ?? -9) - before) > 1 { fail("PDF：換成單頁之後跑到別頁（\(before) → \(session.state?.position.offset ?? -9)）") }

        serial = view.stateSerial
        session.setPageOptions(PageBookOptions(rightToLeft: false, firstPageAlone: false))
        _ = await waitShown(view, after: serial, timeout: 12)
        if library.book(id)?.pageOptions?.rightToLeft != false { fail("PDF：改了翻頁方向，沒有記住") }
        let panel = host(AppearancePanel(session: session).environment(library).environment(SystemAppearance.shared), size: CGSize(width: 300, height: 430), title: "Aa")
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture(panel, "ui-57-pdf-appearance")
        panel.close()
        w.close()

        // 匯出的檔案要和原來的一模一樣
        let copy = output.appendingPathComponent("匯出.pdf")
        defer { try? FileManager.default.removeItem(at: copy) }
        do {
            try library.copyFile(id, to: copy)
            if try Data(contentsOf: copy) != sample.pdf { fail("PDF：匯出的檔案和原來不一樣") }
        } catch { fail("PDF：匯出失敗：\(error.localizedDescription)") }

        // 從書架轉成文字書：書名帶過去，書架上的不動
        await making.propose(shelf: book)
        if making.drafts.first?.options.title != book.title { fail("PDF：從書架轉成文字書，沒有出現確認視窗") }
        making.drafts = []
        log("")
    }

    // MARK: - 設定：翻頁預覽

    private func runSettings() async {
        log("## 設定")
        let library = LibraryStore.shared
        let w = host(TurnSettingsView(advanced: true).environment(library), size: CGSize(width: 680, height: 860), title: "設定")
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        await capture(w, "ui-60-turn-settings")
        w.close()

        // 停在翻到一半、放回去、再翻一頁
        let preview = TurnPreview(PageTurnSettings()), view = preview.view
        let p = host(TurnPreviewHost(view: view), size: CGSize(width: 636, height: 340), title: "試翻")
        _ = await waitUntil(15) { view.stateSerial > 0 && view.isIdle }
        let start = view.stateSerial
        if view.supportsCurl {
            preview.changed(.pose(0.45), 0)
            if !(await waitUntil(5) { view.isInPose }) { fail("設定：調紙張時，書頁沒有停在翻到一半") }
            for (i, preset) in TurnPreset.all.prefix(3).enumerated() {
                view.turnSettings = preset.settings
                try? await Task.sleep(nanoseconds: 400_000_000)
                await capture(p, "ui-61-pose-\(i + 1)")
            }
            preview.finished(.pose(0.45))
            if !(await waitUntil(5) { !view.isInPose && view.isIdle }) { fail("設定：放開滑桿之後，書頁沒有放回去") }
        }
        preview.play()
        if !(await waitUntil(6) { view.stateSerial > start && view.isIdle }) { fail("設定：試翻沒有反應") }
        p.close()

        library.setTurnSettings(TurnPreset.all[2].settings)
        library.saveSettingsNow()
        let saved = (try? String(contentsOf: library.paths.settings, encoding: .utf8)).flatMap { try? PageTurnSettings.parse($0) }
        if saved != TurnPreset.all[2].settings { fail("設定：翻頁手感沒有存進設定檔") }
        library.setTurnSettings(PageTurnSettings())
        log("")
    }

    // MARK: - 翻譯

    private func runTranslate(books: [BookRecord]) async {
        log("## 翻譯")
        let library = LibraryStore.shared, store = TranslateStore.shared, ai = AIStore.shared
        ai.setForTesting([.claude: .ready(models: AIPrograms.builtInClaude, detail: "Claude Code"), .chatgpt: .signedOut, .gemini: .missing, .local: .missing])
        guard let book = books.first(where: { !$0.vertical }) else { return }

        // 繁體 → 簡體 → 繁體，都在這台 Mac 上做；原書不動
        let original = try? Data(contentsOf: library.paths.epub(book.id))
        library.updatePosition(book.id, position: BookPosition(spine: 2, offset: 30, fraction: 0.2), progress: 0.3)
        guard let simple = await store.start(book, TranslateOptions(target: .simplified), .convert), let s = library.book(simple) else {
            fail("翻譯：轉成簡體失敗：\(library.alertMessage ?? "")")
            return
        }
        if (try? BookTranslator.script(of: library.paths.epub(simple))) != .simplified { fail("翻譯：轉出來的不是簡體") }
        if s.position?.offset != 30 || s.position?.spine != 2 { fail("翻譯：新書沒有從原來讀到的地方開始") }
        guard let back = await store.start(s, TranslateOptions(target: .traditional), .convert) else { fail("翻譯：轉回繁體失敗"); return }
        if (try? BookTranslator.script(of: library.paths.epub(back))) != .traditional { fail("翻譯：轉回來的不是繁體") }
        if (try? Data(contentsOf: library.paths.epub(book.id))) != original { fail("翻譯：原書被改動了") }
        log("- 《\(book.title)》→《\(s.title)》→《\(library.book(back)?.title ?? "")》")

        for (name, target, choice) in [("ui-70-translate-convert", TranslateTarget.traditional, AIChoice?.none), ("ui-71-translate-ai", .english, AIChoice.standard(.claude))] {
            let sheet = host(TranslateSheet(book: s, script: .simplified, options: TranslateOptions(target: target, ai: choice)).environment(ai).environment(library),
                             size: CGSize(width: 620, height: 380), title: "翻譯")
            try? await Task.sleep(nanoseconds: 600_000_000)
            await capture(sheet, name)
            sheet.close()
        }

        // 用（假的）AI 翻成英文：中途停在用量上限，再繼續做完
        store.serviceForTesting = { FakeTranslator(choice: $0, limitAfter: 1) }
        await store.start(book, TranslateOptions(target: .english, ai: AIChoice.standard(.claude)), .ai)
        _ = await waitUntil(60) { store.jobs.first?.isActive == false }
        let list = host(MakingView().environment(MakingStore.shared).environment(store).environment(library), size: CGSize(width: 860, height: 300), title: "製書與翻譯")
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture(list, "ui-72-translate-paused")
        if store.jobs.first?.phase != .paused { fail("翻譯：用量到上限時沒有停下來：\(store.jobs.first?.statusText ?? "")") }
        store.serviceForTesting = { FakeTranslator(choice: $0, limitAfter: .max) }
        if let job = store.jobs.first { store.resume(job.id) }
        _ = await waitUntil(90) { store.jobs.first?.isActive == false }
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture(list, "ui-73-translate-done")
        list.close()
        store.serviceForTesting = nil
        guard let job = store.jobs.first, job.phase == .done, let id = job.info.resultID, let made = library.book(id) else {
            fail("翻譯：沒有做完：\(store.jobs.first?.statusText ?? "沒有工作")")
            return
        }
        log("- \(job.title)：\(job.statusText)；書架上寫「\(made.note ?? "")」")
        if made.note?.contains("Claude Opus") != true { fail("翻譯：沒有寫出翻譯的模型") }
        if let (session, w) = await openReader(made, size: CGSize(width: 1000, height: 640), layout: .spread) {
            let serial = session.readerView.stateSerial
            session.turn(.next)
            _ = await waitShown(session.readerView, after: serial, timeout: 12)
            await capture(w, "ui-74-translated")
            w.close()
        }
        for x in [simple, back, id] { library.remove(x) }
        store.remove(job.id)
        library.updatePosition(book.id, position: BookPosition(spine: 0, offset: 0, fraction: 0), progress: 0)
        log("")
    }

    // MARK: - 製書：假的掃描 PDF 從拖入做到放上書架

    private func runMaking() async {
        log("## 製書")
        let library = LibraryStore.shared, making = MakingStore.shared
        guard let sample = SampleScan.make(vertical: true) else { fail("製書測試：產生不了範例掃描檔"); return }
        let pdf = output.appendingPathComponent("論語讀本.pdf")
        do { try sample.pdf.write(to: pdf) } catch { fail("製書測試：\(error.localizedDescription)"); return }
        _ = await library.addFiles([pdf], convert: true)
        guard let draft = making.drafts.first else { fail("製書測試：拖入 PDF 沒有出現確認視窗：\(library.alertMessage ?? "")"); return }
        let ai = AIStore.shared
        ai.setForTesting([.claude: .ready(models: AIPrograms.builtInClaude, detail: "Claude Code"),
                          .chatgpt: .signedOut, .gemini: .missing,
                          .local: .ready(models: [AIModelOption(id: "qwen/qwen3.8-27b", name: "qwen3.8-27b", note: "已載入")], detail: "LM Studio")],
                         answers: [.claude: .init(text: "剛才回答的是 Claude Opus 5.6（3 秒）", isGood: true)])
        let sheet = host(MakeSheet(draft: draft).environment(ai), size: CGSize(width: 660, height: 560), title: "把掃描 PDF 轉成書")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(sheet, "ui-7-make-sheet")
        sheet.close()
        var withAI = draft
        withAI.options.ai = AIPlan(scan: AIChoice.standard(.claude), proof: AIChoice.standard(.chatgpt))
        let sheet2 = host(MakeSheet(draft: withAI).environment(ai), size: CGSize(width: 660, height: 560), title: "把掃描 PDF 轉成書")
        let settings = host(AISettingsView().environment(ai), size: CGSize(width: 680, height: 760), title: "設定")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(sheet2, "ui-12-make-sheet-ai")
        await capture(settings, "ui-13-ai-settings")
        sheet2.close()
        settings.close()

        let list = host(MakingView().environment(making).environment(TranslateStore.shared).environment(library), size: CGSize(width: 860, height: 300), title: "製書與翻譯")
        let start = Date()
        await making.start(draft)
        _ = await waitUntil(60) { (making.jobs.first?.done ?? 0) >= 2 }
        await capture(list, "ui-8-making")
        _ = await waitUntil(300) { making.jobs.first.map { !$0.isActive } ?? true }
        try? await Task.sleep(nanoseconds: 400_000_000)
        await capture(list, "ui-9-made")
        list.close()
        guard let job = making.jobs.first, job.phase == .done, let made = job.info.bookID, library.book(made) != nil else {
            fail("製書測試：沒有做完：\(making.jobs.first?.statusText ?? "沒有工作")")
            return
        }
        let text = (try? String(contentsOf: making.project(job.id).text, encoding: .utf8)) ?? ""
        let cer = EditDistance.characterErrorRate(truth: sample.truth, result: text, punctuation: false)
        log(String(format: "- 直排範例 %d 頁，%.0f 秒做完，錯字率 %.2f%%", job.total, Date().timeIntervalSince(start), cer * 100))
        if cer > 0.2 { fail(String(format: "製書測試：錯字率太高（%.1f%%）", cer * 100)) }

        let proof = host(ProofView(jobID: job.id, title: job.info.options.title).environment(making), size: CGSize(width: 1000, height: 640), title: "對照原書")
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        await capture(proof, "ui-11-proof")
        proof.close()

        await runAIReview(job, truth: sample.truth, before: cer)

        // 重新輸出過，書架上是新的檔案
        guard let id = making.jobs.first?.info.bookID, let book = library.book(id) else { fail("製書測試：重新輸出之後，書架上找不到書"); return }
        let session = ReaderSession(bookID: id, epubURL: library.paths.epub(id), cacheURL: library.paths.cache(id), position: nil,
                                    appearance: ReaderAppearance(), turnSettings: PageTurnSettings())
        let w = host(ReaderScreen(session: session).environment(library).environment(MakingStore.shared).environment(SystemAppearance.shared),
                     size: CGSize(width: 1000, height: 640), title: book.title)
        await session.open()
        if await waitShown(session.readerView, after: 0, timeout: 25) {
            for _ in 0 ..< 2 {
                let serial = session.readerView.stateSerial
                session.turn(.next)
                _ = await waitShown(session.readerView, after: serial, timeout: 12)
            }
            await capture(w, "ui-10-made-book")
        } else {
            fail("製書測試：做好的書打不開")
        }
        w.close()
        await runCompare(job.id, id)
        await runBatch(pdf: pdf)
        log("")
    }

    // MARK: - 書籤、螢光筆、筆記、搜尋

    private func openReader(_ book: BookRecord, size: CGSize, layout: LayoutMode) async -> (ReaderSession, NSWindow)? {
        let library = LibraryStore.shared
        var a = ReaderAppearance()
        a.layout = layout
        a.autoNight = false
        a.theme = .white
        library.setAppearance(a)
        let session = ReaderSession(bookID: book.id, epubURL: library.paths.file(book), cacheURL: library.paths.cache(book.id), content: book.content ?? .epub,
                                    title: book.title, author: book.author, pageOptions: book.pageOptions ?? PageBookOptions(), position: nil,
                                    notes: library.notes(book.id), appearance: a, turnSettings: PageTurnSettings())
        session.onPageOptionsChange = { [weak session] o in
            if let session { LibraryStore.shared.setPageOptions(session.bookID, o) }
        }
        session.onPositionChange = { [weak session] p, x in
            if let session { LibraryStore.shared.updatePosition(session.bookID, position: p, progress: x) }
        }
        session.onNotesChange = { [weak session] n in
            if let session { LibraryStore.shared.saveNotes(n, for: session.bookID) }
        }
        let w = host(ReaderScreen(session: session).environment(library).environment(MakingStore.shared).environment(SystemAppearance.shared),
                     size: size, title: book.title)
        await session.open()
        guard await waitShown(session.readerView, after: 0, timeout: 25) else {
            fail("《\(book.title)》打不開")
            w.close()
            return nil
        }
        return (session, w)
    }

    private func jump(_ session: ReaderSession, _ spine: Int, _ offset: Int) async -> Bool {
        if session.state?.shows(spine: spine, offset: offset) == true { return true }
        let serial = session.readerView.stateSerial
        session.go(spine: spine, offset: offset)
        _ = await waitShown(session.readerView, after: serial, timeout: 10)
        return session.state?.shows(spine: spine, offset: offset) == true
    }

    private func raw(_ session: ReaderSession, _ spine: Int, _ a: Int, _ b: Int) -> String {
        guard let r = session.texts?.chapter(spine)?.raw, a <= b, b <= r.count else { return "" }
        return String(decoding: r[a ..< b], as: UTF16.self)
    }

    private func runNotes(_ book: BookRecord, _ tag: String) async {
        log("## 書籤、螢光筆、搜尋：《\(book.title)》")
        guard let (session, w) = await openReader(book, size: CGSize(width: 1000, height: 640), layout: .spread) else { return }
        defer { w.close() }
        let view = session.readerView, library = LibraryStore.shared
        guard let texts = session.texts else { fail("\(tag)：讀不到書的文字"); return }

        // 1. 直接讀 XHTML 算的位置，要和網頁裡的一模一樣
        var checked = 0
        for i in texts.paths.indices {
            guard let c = texts.chapter(i), c.raw.count > 0, await jump(session, i, min(c.raw.count / 2, c.raw.count - 1)),
                  let info = view.currentPageInfo, session.state?.spine == i else { continue }
            if info.totalChars != c.raw.count { fail("\(tag)：第 \(i) 章字數不同：網頁 \(info.totalChars)、直接讀 \(c.raw.count)") }
            let a = info.offset, b = min(info.end, a + 40)
            if b > a, let picked = await view.select(a, b), picked != raw(session, i, a, b) { fail("\(tag)：第 \(i) 章第 \(a) 字起的文字對不上") }
            session.endSelection()
            checked += 1
        }
        log("- 位置核對：\(checked) 章")
        if checked < texts.paths.count / 2 { fail("\(tag)：只核對了 \(checked)／\(texts.paths.count) 章") }

        // 2. 搜尋：跳到中間那一筆
        let query = tag == "v" ? "君子" : "子曰"
        session.searchQuery = query
        session.setPanel(.search)
        _ = await waitUntil(8) { session.searchResult?.query == query && !session.isSearching }
        try? await Task.sleep(nanoseconds: 600_000_000)
        await capture(w, "ui-20-search-\(tag)")
        session.setPanel(nil)
        guard let hits = session.searchResult?.hits, hits.count > 4 else { fail("\(tag)：搜尋「\(query)」只有 \(session.searchResult?.hits.count ?? -1) 筆"); return }
        let hit = hits[hits.count / 2]
        session.showHit(hit.id)
        _ = await waitUntil(8) { session.state?.shows(spine: hit.spine, offset: hit.start) == true && view.isIdle }
        try? await Task.sleep(nanoseconds: 700_000_000)
        if session.state?.shows(spine: hit.spine, offset: hit.start) != true { fail("\(tag)：沒有跳到搜尋結果") }
        await capture(w, "ui-21-hit-\(tag)")
        log("- 搜尋「\(query)」：\(hits.count) 筆；畫得出標示：\(view.marksWork ? "可以" : "不行")")
        if !view.marksWork { fail("\(tag)：這台 Mac 的 WebKit 畫不出螢光筆") }
        // 連按「下一筆」「上一筆」，中間不等
        session.nextHit()
        if session.findIndex != hit.id + 1 { fail("\(tag)：下一筆沒有前進") }
        session.previousHit()
        _ = await waitUntil(6) { session.state?.shows(spine: hit.spine, offset: hit.start) == true && view.isIdle }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if session.state?.shows(spine: hit.spine, offset: hit.start) != true { fail("\(tag)：下一筆再上一筆，沒有回到原處") }
        session.closeFind()

        // 3. 用滑鼠拖曳選字，跳出選單
        guard let s = session.state else { return }
        let start = s.position.offset + 6
        try? await Task.sleep(nanoseconds: 400_000_000)
        if let from = await view.box(start, start + 1), let to = await view.box(start + 9, start + 10) {
            await drag(w, view, from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: to.midX, y: to.midY))
            _ = await waitUntil(3) { session.selection != nil }
            if let picked = session.selection {
                log("- 滑鼠選字：「\(session.text(of: picked))」")
                try? await Task.sleep(nanoseconds: 800_000_000)
                await captureScreen(w, "ui-22-menu-\(tag)")
            } else {
                fail("\(tag)：用滑鼠拖曳選字，沒有跳出選單")
            }
        } else {
            log("- 注意：第一段文字不在畫面上，略過滑鼠選字")
        }
        session.endSelection()
        try? await Task.sleep(nanoseconds: 500_000_000)

        // 4. 畫螢光筆（各種顏色）、寫筆記、加書籤
        let spine = s.spine
        func pick(_ a: Int, _ b: Int) -> ReaderSelection {
            ReaderSelection(spine: spine, start: a, end: b, text: raw(session, spine, a, b), markID: nil, sourcePage: nil, rect: .zero)
        }
        var firstID: String?
        for (i, color) in MarkColor.allCases.enumerated() {
            let a = start + i * 14
            guard a + 10 < s.endOffset else { break }
            let id = session.highlight(pick(a, a + 10), color)
            if i == 0 { firstID = id }
            if i % 2 == 1, let id { session.setNote("測試筆記", id) }
        }
        session.toggleBookmark()
        try? await Task.sleep(nanoseconds: 900_000_000)
        await capture(w, "ui-23-marks-\(tag)")
        if let live = loadShot("ui-23-marks-\(tag)") {
            let c = markColors(live)
            if c.yellow < 300 { fail("\(tag)：畫面上看不到螢光筆") }
            if c.orange > 200 { fail("\(tag)：關掉搜尋以後，橘色標示還在") }
        }
        if !view.showsRibbon || !session.isBookmarked { fail("\(tag)：加了書籤，沒有出現緞帶") }
        if view.supportsCurl, let image = await view.curlPreview(forward: true, progress: 0.35, cornerDrag: true) {
            save(image, "ui-24-marks-curl-\(tag)")
            let c = markColors(image)
            if c.yellow < 300 { fail("\(tag)：翻頁時看不到螢光筆") }
            if c.orange > 200 { fail("\(tag)：翻頁時還看得到搜尋標示") }
        }

        // 5. 點螢光筆：跳出選單，可以寫筆記
        if let id = firstID, let mark = session.notes.highlight(id), let box = await view.box(mark.start + 1, mark.start + 2) {
            let p = CGPoint(x: box.midX, y: box.midY)
            await drag(w, view, from: p, to: p)
            _ = await waitUntil(3) { session.selection != nil }
            if session.selection?.markID != id { fail("\(tag)：點螢光筆，沒有跳出它的選單") }
            session.endSelection()
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        if library.notes(book.id) != session.notes { fail("\(tag)：筆記存檔和畫面上的不一樣") }

        // 6. 翻走再回來：標記還在；筆記面板
        let marks = session.notes.highlights.count
        var serial = view.stateSerial
        session.turn(.next)
        _ = await waitShown(view, after: serial, timeout: 8)
        if view.showsRibbon { fail("\(tag)：翻到下一頁，書籤緞帶還在") }
        serial = view.stateSerial
        session.turn(.previous)
        _ = await waitShown(view, after: serial, timeout: 8)
        if !view.showsRibbon { fail("\(tag)：翻回來，書籤緞帶不見了") }
        session.setPanel(.notes)
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(w, "ui-25-notes-\(tag)")
        session.setPanel(nil)
        session.toggleBookmark()
        if session.isBookmarked { fail("\(tag)：書籤拿不掉") }
        log("- 螢光筆 \(marks) 段")

        // 7. 選單本身的樣子（寫筆記）
        if let id = session.notes.highlights.first(where: { !$0.note.isEmpty })?.id, let h = session.notes.highlight(id) {
            var sel = pick(h.start, h.end)
            sel.markID = id
            for editing in Self.canDrawMenus ? [false, true] : [] {
                log("- 選單（\(editing ? "寫筆記" : "一般")）")
                let menu = host(SelectionMenu(session: session, selection: sel, editing: editing) {}.padding(20),
                                size: CGSize(width: 340, height: 300), title: "選單")
                try? await Task.sleep(nanoseconds: 500_000_000)
                await capture(menu, editing ? "ui-27-note-\(tag)" : "ui-26-menu-\(tag)")
                menu.close()
            }
        }
        log("")
    }

    /// GitHub 的 Intel 機器是虛擬機，沒有真正的顯示晶片，macOS 畫這個選單時會自己中止；那裡不拍
    private static var canDrawMenus: Bool {
        #if arch(x86_64)
        return false
        #else
        return true
        #endif
    }

    // MARK: - 對照原書：在閱讀器裡找到原書的那一行，改字、更新、還原

    private func runCompare(_ jobID: String, _ bookID: String) async {
        log("## 對照原書與改錯字")
        let making = MakingStore.shared, library = LibraryStore.shared, p = making.project(jobID)
        guard let book = library.book(bookID), let (session, w) = await openReader(book, size: CGSize(width: 1000, height: 640), layout: .single) else { return }
        defer { w.close() }
        let original = (try? String(contentsOf: p.text, encoding: .utf8)) ?? ""
        guard let texts = session.texts, let info = try? p.loadInfo(), let range = info.pages else { fail("對照：讀不到書"); return }
        // 書中間的一句「子曰」：畫螢光筆，等一下看它有沒有跟著搬
        let hits = texts.search("子曰").hits
        guard hits.count > 4 else { fail("對照：做好的書裡只有 \(hits.count) 個「子曰」"); return }
        let hit = hits[hits.count / 2]
        _ = await jump(session, hit.spine, hit.start)
        let sel = ReaderSelection(spine: hit.spine, start: hit.start, end: hit.end + 6, text: "", markID: nil, sourcePage: session.state?.sourcePage, rect: .zero)
        guard let mark = session.highlight(sel, .green).flatMap({ session.notes.highlight($0) }) else { fail("對照：畫不上螢光筆"); return }
        session.toggleBookmark()
        let passage = session.passage(sel)
        let place = await Task.detached { LineLocator.find(passage, in: p, pages: range) }.value
        log("- 「\(mark.text)」在原書第 \(place?.page ?? -1) 頁（\(place?.line ?? "找不到那一行")），段落從第 \(passage.page ?? -1) 頁開始")
        guard let line = place?.line, let raw = place.flatMap({ p.loadPage($0.page) })?.lines.first(where: { $0.identity == line }) else {
            fail("對照：找不到原書的那一行")
            return
        }

        let was = Patch.apply(p.loadPatches().filter { $0.lineKey == line }, to: raw.text)
        do { try p.setHumanText("新加的字" + was, for: raw) } catch { fail("對照：\(error.localizedDescription)"); return }
        let proof = host(ProofView(jobID: jobID, title: book.title, passage: passage).environment(making), size: CGSize(width: 1000, height: 640), title: "對照原書")
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        await capture(proof, "ui-30-compare")
        proof.close()

        for (step, name) in ["改字", "還原"].enumerated() {
            if step == 1 { try? p.savePatches(MakeProject.removingHumanText(line, in: p.loadPatches())) }
            let before = session.bookID, serial = session.readerView.stateSerial
            making.export(jobID)
            guard await waitUntil(60, { session.bookID != before }), await waitShown(session.readerView, after: serial, timeout: 20) else {
                fail("對照：\(name)之後，閱讀視窗沒有換成新的書（\(session.bookID == before ? "還是舊的" : "換了但沒有顯示")，\(session.errorMessage ?? "沒有錯誤訊息")，\(making.jobs.first { $0.id == jobID }?.statusText ?? "")）")
                return
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await capture(w, "ui-31-after-\(step + 1)")
            let text = (try? String(contentsOf: p.text, encoding: .utf8)) ?? ""
            if step == 0, !text.contains("新加的字") { fail("對照：改的字沒有進到書裡") }
            if step == 1, text != original { fail("對照：還原之後和原來不一樣") }
            if session.texts?.search("新加的字").hits.count != (step == 0 ? 1 : 0) { fail("對照：\(name)之後，閱讀器裡的文字不對") }
            let moved = session.notes.highlights.first
            if moved?.text != mark.text || moved.map({ session.texts?.chapter($0.spine)?.text($0.start, $0.end) }) != mark.text {
                fail("對照：\(name)之後，螢光筆沒有跟著原來的字：「\(moved?.text ?? "不見了")」")
            }
            if session.notes.bookmarks.count != 1 || !session.isBookmarked { fail("對照：\(name)之後，書籤或閱讀位置跑掉了") }
            if library.book(before) != nil || library.book(session.bookID) == nil { fail("對照：書架上沒有換成新的書") }
            if library.notes(session.bookID) != session.notes || !library.notes(before).isEmpty { fail("對照：筆記檔沒有搬過去") }
            _ = await waitUntil(10) { making.job(forBook: session.bookID)?.phase == .done }
        }
        log("- 改字、還原都有更新到閱讀器，螢光筆和書籤跟著搬")
        log("")
    }

    // MARK: - 整批處理：拖進一個資料夾

    private func runBatch(pdf: URL) async {
        log("## 整批處理")
        let making = MakingStore.shared, fm = FileManager.default
        let folder = output.appendingPathComponent("老書")
        defer { try? fm.removeItem(at: folder) }
        do {
            try fm.createDirectory(at: folder.appendingPathComponent("下冊"), withIntermediateDirectories: true)
            for name in ["論語讀本.pdf", "論語讀本（二）.pdf", "下冊/論語讀本（三）.pdf"] { try fm.copyItem(at: pdf, to: folder.appendingPathComponent(name)) }
        } catch { fail("整批：\(error.localizedDescription)"); return }
        await LibraryStore.shared.addFiles([folder], convert: true)
        guard var batch = making.batch, batch.items.count == 3 else { fail("整批：拖入資料夾沒有出現清單（\(making.batch?.items.count ?? 0) 份）"); return }
        if batch.items.filter(\.known).map(\.draft.url.lastPathComponent) != ["論語讀本.pdf"] || batch.chosen.count != 2 { fail("整批：做過的 PDF 沒有自動取消勾選") }
        let sheet = host(BatchSheet(batch: batch).environment(AIStore.shared), size: CGSize(width: 720, height: 560), title: "整批")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(sheet, "ui-40-batch")
        sheet.close()

        // 只做前兩頁，看排隊、全部停止、全部繼續
        for i in batch.items.indices { batch.items[i].draft.options.lastPage = 2 }
        batch.direction = .vertical
        let list = host(MakingView().environment(making).environment(TranslateStore.shared).environment(LibraryStore.shared), size: CGSize(width: 860, height: 420), title: "製書與翻譯")
        await making.start(batch)
        making.stopAll()
        _ = await waitUntil(60) { making.stoppable.isEmpty }
        if making.paused.count != 2 { fail("整批：全部停止之後，有 \(making.paused.count) 本停住（應該 2 本）") }
        try? await Task.sleep(nanoseconds: 400_000_000)
        await capture(list, "ui-41-batch-paused")
        making.resumeAll()
        _ = await waitUntil(180) { making.activeCount == 0 }
        try? await Task.sleep(nanoseconds: 400_000_000)
        await capture(list, "ui-42-batch-done")
        list.close()
        if making.jobs.filter({ $0.phase == .done }).count != 3 { fail("整批：沒有全部做完：" + making.jobs.map(\.statusText).joined(separator: "、")) }
        log("- 拖入資料夾：3 份 PDF，1 份做過自動略過，另外 2 份停止後可以全部繼續")
    }

    /// 送出和真的滑鼠一樣的事件：按下、拖曳、放開。from 和 to 相同就是點一下。座標是 ReaderView 裡的位置。
    private func drag(_ w: NSWindow, _ view: ReaderView, from: CGPoint, to: CGPoint) async {
        func send(_ type: NSEvent.EventType, _ p: CGPoint) async {
            if let e = NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                w.sendEvent(e)
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        await send(.leftMouseDown, from)
        if from != to {
            for i in 1 ... 5 {
                let t = CGFloat(i) / 5
                await send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            }
        }
        await send(.leftMouseUp, to)
    }

    /// 用假的 AI（照標準答案回答）走一遍看圖核對：確認修改有套用、可以還原、停在用量上限時不會壞掉
    private func runAIReview(_ job: MakeJob, truth: String, before: Double) async {
        let making = MakingStore.shared
        func finished() async -> MakeJob? {
            _ = await waitUntil(120) { making.jobs.first { $0.id == job.id }.map { !$0.isActive } ?? true }
            return making.jobs.first { $0.id == job.id }
        }
        func rate() -> Double {
            let text = (try? String(contentsOf: making.project(job.id).text, encoding: .utf8)) ?? ""
            return EditDistance.characterErrorRate(truth: truth, result: text, punctuation: false)
        }
        let plan = AIPlan(scan: AIChoice.standard(.claude))
        making.serviceForTesting = { FakeAI(choice: $0, truth: truth, limitAfter: 1) }
        making.review(job.id, plan, redo: false)
        guard let first = await finished(), first.phase == .done, first.info.aiProblem != nil else { fail("AI 測試：用量到上限時沒有照樣做成書"); return }
        let list = host(MakingView().environment(making).environment(TranslateStore.shared).environment(LibraryStore.shared), size: CGSize(width: 860, height: 300), title: "製書與翻譯")
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture(list, "ui-14-ai-stopped")
        making.serviceForTesting = { FakeAI(choice: $0, truth: truth, limitAfter: .max) }
        making.resume(job.id)
        guard let second = await finished(), second.phase == .done, second.info.aiProblem == nil, let message = second.info.aiMessage else {
            fail("AI 測試：沒有接著做完：\(making.jobs.first?.statusText ?? "")")
            return
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        await capture(list, "ui-15-ai-done")
        list.close()
        let after = rate()
        if !message.hasPrefix("Claude Opus") { fail("AI 測試：結果沒有寫出模型全名：\(message)") }
        log(String(format: "- 假 AI 看圖核對：\(message)，錯字率 %.2f%% → %.2f%%", before * 100, after * 100))
        if after > before { fail("AI 測試：核對之後錯字反而變多") }

        let sheet = host(AIReviewSheet(job: second, plan: plan).environment(making).environment(AIStore.shared), size: CGSize(width: 640, height: 320), title: "用 AI 核對")
        let proof = host(ProofView(jobID: job.id, title: job.info.options.title).environment(making), size: CGSize(width: 1000, height: 640), title: "對照原書")
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        await capture(sheet, "ui-16-ai-sheet")
        await capture(proof, "ui-17-ai-proof")
        sheet.close()
        proof.close()

        // 拿掉 AI 改的字：回到原來的結果
        making.removeAI(job.id)
        _ = await finished()
        if abs(rate() - before) > 0.0001 { fail("AI 測試：拿掉 AI 的修改之後，和原來的結果不一樣") }
        making.serviceForTesting = nil
    }

    private func host<V: SwiftUI.View>(_ view: V, size: CGSize, title: String) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 12, y: 40), size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        // 和正式的閱讀視窗一樣：標題列透明、不顯示標題
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(size)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    /// 連同跳出來的選單（另一個視窗）一起拍
    private func captureScreen(_ window: NSWindow, _ name: String) async {
        guard let screen = NSScreen.main?.frame else { return }
        let f = window.frame
        await screenshot(["-R\(Int(max(0, f.minX))),\(Int(max(0, screen.maxY - f.maxY))),\(Int(f.width)),\(Int(f.height))"], name)
    }

    /// 用系統的截圖工具拍整個視窗（網頁、Metal、半透明都拍得到）
    private func capture(_ window: NSWindow, _ name: String) async {
        await screenshot(["-o", "-l\(window.windowNumber)"], name)
    }

    private func screenshot(_ what: [String], _ name: String) async {
        let url = output.appendingPathComponent("shots/\(name).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x"] + what + [url.path]
        guard (try? p.run()) != nil else { log("- 注意：不能執行截圖工具"); return }
        _ = await waitUntil(6) { !p.isRunning }
        if p.isRunning { p.terminate() }
        if FileManager.default.fileExists(atPath: url.path) {
            log("  - 截圖：shots/\(name).png")
        } else {
            log("  - 注意：\(name) 拍不到（可能沒有螢幕錄製權限）")
        }
    }

    // MARK: - 工具

    /// 和左上角紙色不同的像素比例
    private func inkRatio(_ image: CGImage) -> Double {
        let w = 200, h = 200
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 1 }
        var different = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let d = (0 ..< 3).map { abs(Int(px[i + $0]) - Int(px[$0])) }.max() ?? 0
            if d > 24 { different += 1 }
        }
        return Double(different) / Double(w * h)
    }

    /// 白色紙上，黃色螢光筆和橘色搜尋標示各有幾個像素
    private func markColors(_ image: CGImage) -> (yellow: Int, orange: Int) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var yellow = 0, orange = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i] > 235 {
            let g = px[i + 1], b = px[i + 2]
            if g > 222, b < 200 { yellow += 1 } else if g >= 170, g <= 212, b < 160 { orange += 1 }
        }
        return (yellow, orange)
    }

    private func loadShot(_ name: String) -> CGImage? {
        let url = output.appendingPathComponent("shots/\(name).png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func waitShown(_ view: ReaderView, after serial: Int, timeout: Double) async -> Bool {
        await waitUntil(timeout) { view.stateSerial > serial && view.isIdle }
    }

    private func waitUntil(_ timeout: Double, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    private func shot(_ view: ReaderView, _ name: String) async {
        await view.waitForPaint()
        guard let image = await view.snapshot() else {
            fail("\(name)：無法拍照")
            return
        }
        if !(await view.isStyled()) { fail("\(name)：書頁沒有套用閱讀器的樣式") }
        if inkRatio(image) < 0.0005 { fail("\(name)：整頁空白") }
        save(image, name)
    }

    private func save(_ image: CGImage, _ name: String) {
        let url = output.appendingPathComponent("shots/\(name).png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        if CGImageDestinationFinalize(dest) {
            shotCount += 1
            log("  - 截圖：shots/\(name).png")
        }
    }

    /// 邊跑邊寫：萬一中途當掉，看得出停在哪裡
    private func log(_ s: String) {
        lines.append(s)
        writeReport()
    }

    private func writeReport() {
        try? (lines.joined(separator: "\n") + "\n").write(to: output.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
    }

    private func fail(_ s: String) {
        failures.append(s)
        log("- ❌ \(s)")
    }
}

/// 假的看圖 AI：把每一行對到標準答案裡最像的一段，照答案回答。第一行故意說看不清楚。
private final class FakeAI: AIService, @unchecked Sendable {
    let choice: AIChoice
    let parallel = 1
    private let truth: [Character]
    private let limitAfter: Int
    private var asked = 0

    init(choice: AIChoice, truth: String, limitAfter: Int) {
        self.choice = choice
        self.truth = truth.filter { !$0.isWhitespace }
        self.limitAfter = limitAfter
    }

    func ask(_ r: AIRequest) throws -> AIReply {
        asked += 1
        if asked > limitAfter { throw AIError.limit(choice.provider, "測試") }
        guard r.image != nil else { throw AIError.failed(choice.provider, "沒有收到書頁圖片") }
        let rows = r.prompt.components(separatedBy: "電腦的辨識結果：\n").last?.split(separator: "\n") ?? []
        let lines = rows.enumerated().compactMap { i, row -> [String: Any]? in
            let parts = row.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let id = Int(parts[0]) else { return nil }
            let line = Array(parts[1].filter { !$0.isWhitespace })
            return ["id": id, "text": i == 0 ? String(line.dropLast()) + "也" : best(line), "sure": i != 0]
        }
        return AIReply(json: try JSONSerialization.data(withJSONObject: ["lines": lines]), usage: AIUsage(input: 3000, output: 400))
    }

    func cancel() {}

    /// 答案裡和這一行最像的一段；都不像（書眉、頁碼）就照原樣
    private func best(_ line: [Character]) -> String {
        guard line.count >= 4, !truth.isEmpty else { return String(line) }
        // 起點可以在答案的任何位置，記住從哪裡開始
        var cost = [Int](repeating: 0, count: truth.count + 1), start = Array(0 ... truth.count)
        for (i, c) in line.enumerated() {
            var diagonal = cost[0], diagonalStart = start[0]
            cost[0] = i + 1
            for j in 1 ... truth.count {
                let up = cost[j], upStart = start[j]
                let change = diagonal + (c == truth[j - 1] ? 0 : 1)
                if change <= up + 1, change <= cost[j - 1] + 1 { (cost[j], start[j]) = (change, diagonalStart) }
                else if up <= cost[j - 1] { (cost[j], start[j]) = (up + 1, upStart) }
                else { (cost[j], start[j]) = (cost[j - 1] + 1, start[j - 1]) }
                (diagonal, diagonalStart) = (up, upStart)
            }
        }
        let end = cost.indices.min { cost[$0] < cost[$1] } ?? 0
        guard cost[end] * 3 <= line.count, start[end] < end else { return String(line) }
        return String(truth[start[end] ..< end])
    }
}

/// 假的翻譯：前面加上 EN，其他照抄
private final class FakeTranslator: AIService, @unchecked Sendable {
    let choice: AIChoice
    let parallel = 1
    private let limitAfter: Int
    private var asked = 0

    init(choice: AIChoice, limitAfter: Int) { (self.choice, self.limitAfter) = (choice, limitAfter) }

    func ask(_ r: AIRequest) throws -> AIReply {
        asked += 1
        if asked > limitAfter { throw AIError.limit(choice.provider, "測試") }
        let items = r.prompt.split(separator: "\n").compactMap { row -> [String: Any]? in
            let p = row.split(separator: "\t", maxSplits: 1)
            return p.count == 2 ? Int(p[0]).map { ["id": $0, "text": "EN " + String(p[1])] } : nil
        }
        // 會用到上限的那一次只答一半，才停在半路上
        let answered = limitAfter == .max ? items : Array(items.prefix(items.count / 2))
        return AIReply(json: try JSONSerialization.data(withJSONObject: ["items": answered, "names": [Any]()]), usage: AIUsage(input: 3000, output: 2000), model: "claude-opus-5-6")
    }

    func cancel() {}
}
