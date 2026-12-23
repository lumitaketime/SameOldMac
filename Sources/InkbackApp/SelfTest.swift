import AppKit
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

    // MARK: - 工具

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
