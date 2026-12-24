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
        await runMaking()

        log("")
        if failures.isEmpty {
            log("**結果：全部通過**")
        } else {
            log("**結果：\(failures.count) 項失敗**")
            for f in failures { log("- ❌ \(f)") }
        }
        let report = lines.joined(separator: "\n") + "\n"
        try? report.write(to: output.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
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

        let shelf = host(LibraryView().environment(library).environment(MakingStore.shared).environment(system), size: CGSize(width: 1000, height: 640), title: "書庫")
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
        let w = host(ReaderScreen(session: session).environment(library).environment(system),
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

        session.setTOCVisible(true)
        try? await Task.sleep(nanoseconds: 800_000_000)
        await capture(w, "ui-5-toc")
        session.setTOCVisible(false)

        let panel = host(AppearancePanel(session: session).environment(library).environment(system),
                         size: CGSize(width: 340, height: 620), title: "Aa")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(panel, "ui-6-appearance")
        panel.close()
        w.close()
        log("")
    }

    // MARK: - 製書：假的掃描 PDF 從拖入做到放上書架

    private func runMaking() async {
        log("## 製書")
        let library = LibraryStore.shared, making = MakingStore.shared
        guard let sample = SampleScan.make(vertical: true) else { fail("製書測試：產生不了範例掃描檔"); return }
        let pdf = output.appendingPathComponent("論語讀本.pdf")
        do { try sample.pdf.write(to: pdf) } catch { fail("製書測試：\(error.localizedDescription)"); return }
        _ = await library.addFiles([pdf])
        guard let draft = making.drafts.first else { fail("製書測試：拖入 PDF 沒有出現確認視窗：\(library.alertMessage ?? "")"); return }
        let ai = AIStore.shared
        ai.setForTesting([.claude: .ready(models: [AIModelOption(id: "opus", name: "Opus", note: "建議", efforts: ["low", "medium", "high"])], detail: "Claude Code"),
                          .chatgpt: .signedOut, .gemini: .missing,
                          .local: .ready(models: [AIModelOption(id: "qwen/qwen3.8-27b", name: "qwen3.8-27b", note: "已載入")], detail: "LM Studio")])
        let sheet = host(MakeSheet(draft: draft).environment(ai), size: CGSize(width: 660, height: 560), title: "把掃描 PDF 轉成書")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(sheet, "ui-7-make-sheet")
        sheet.close()
        var withAI = draft
        withAI.options.ai = AIPlan(scan: AIChoice.standard(.claude), proof: AIChoice.standard(.chatgpt))
        let sheet2 = host(MakeSheet(draft: withAI).environment(ai), size: CGSize(width: 660, height: 560), title: "把掃描 PDF 轉成書")
        let settings = host(AISettingsView().environment(ai), size: CGSize(width: 640, height: 560), title: "設定")
        try? await Task.sleep(nanoseconds: 700_000_000)
        await capture(sheet2, "ui-12-make-sheet-ai")
        await capture(settings, "ui-13-ai-settings")
        sheet2.close()
        settings.close()

        let list = host(MakingView().environment(making).environment(library), size: CGSize(width: 860, height: 300), title: "製書中")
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
        let w = host(ReaderScreen(session: session).environment(library).environment(SystemAppearance.shared),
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
        log("")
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
        let list = host(MakingView().environment(making).environment(LibraryStore.shared), size: CGSize(width: 860, height: 300), title: "製書中")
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

    /// 用系統的截圖工具拍整個視窗（網頁、Metal、半透明都拍得到）
    private func capture(_ window: NSWindow, _ name: String) async {
        let url = output.appendingPathComponent("shots/\(name).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(window.windowNumber)", url.path]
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

    private func log(_ s: String) {
        lines.append(s)
    }

    private func fail(_ s: String) {
        failures.append(s)
        lines.append("- ❌ \(s)")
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
