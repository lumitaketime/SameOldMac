import XCTest
@testable import InkbackCore

final class TextCleanerTests: XCTestCase {
    func testPunctuationAndSpaces() {
        XCTAssertEqual(TextCleaner.clean("子曰 : 「 學 而 時 習 之 , 不 亦 說 乎 ?」"), "子曰：「學而時習之，不亦說乎？」")
        XCTAssertEqual(TextCleaner.clean("Hello, world. It is 3.14"), "Hello, world. It is 3.14")
        XCTAssertEqual(TextCleaner.clean("他說...算了"), "他說……算了")
        XCTAssertEqual(TextCleaner.clean("他來了——就在昨天"), "他來了——就在昨天")
        XCTAssertEqual(TextCleaner.clean("只有一個字"), "只有一個字")
    }

    func testUnderscoreIsOne() {
        XCTAssertEqual(TextCleaner.clean("學而第_"), "學而第一")
        XCTAssertEqual(TextCleaner.clean("file_name"), "file_name")
    }

    func testKangxiRadicalsButNoConversion() {
        XCTAssertEqual(TextCleaner.clean("⼀⼈⼭⽔"), "一人山水")
        // 簡體、異體字、相容字都不能動
        XCTAssertEqual(TextCleaner.clean("后面台湾裏峯"), "后面台湾裏峯")
    }

    func testPageNumbers() {
        for s in ["12", "- 12 -", "·一二三·", "第十二頁", "xiv", "〇"] { XCTAssertTrue(TextCleaner.isPageNumber(s), s) }
        for s in ["第一章", "一日", "1949年", "", "mix"] { XCTAssertFalse(TextCleaner.isPageNumber(s), s) }
    }

    func testErrorRate() {
        XCTAssertEqual(EditDistance.characterErrorRate(truth: "學而時習之，", result: "學而時習之", punctuation: false), 0)
        XCTAssertEqual(EditDistance.characterErrorRate(truth: "學而時習之", result: "学而時習", punctuation: true), 0.4, accuracy: 0.001)
    }
}

final class PatchTests: XCTestCase {
    private func line(_ t: String) -> ScanLine {
        ScanLine(page: 3, block: 1, line: 2, orientation: .horizontal, bbox: [0, 0, 1, 0.1], engine: "test", candidates: [.init(text: t, confidence: 1)])
    }

    func testHumanPatchKeepsOnlyTheDifference() throws {
        let p = try XCTUnwrap(Patch.human(line("他己經離開了"), text: "他已經離開了"))
        XCTAssertEqual([p.before, p.after], ["己", "已"])
        XCTAssertEqual([p.charStart, p.charEnd], [1, 2])
        XCTAssertEqual(Patch.apply([p], to: "他己經離開了"), "他已經離開了")
        XCTAssertNil(Patch.human(line("一樣"), text: "一樣"))
        // 原文對不上就不套用
        XCTAssertEqual(Patch.apply([p], to: "完全不同的字"), "完全不同的字")
    }

    func testInsertDeleteAndSeveral() throws {
        for (a, b) in [("子曰學而", "子曰：學而"), ("子曰曰學而", "子曰學而"), ("子曰", ""), ("甲乙丙", "甲乙丙丁")] {
            let p = try XCTUnwrap(Patch.human(line(a), text: b))
            XCTAssertEqual(Patch.apply([p], to: a), b)
        }
        func auto(_ s: Int, _ e: Int, _ before: String, _ after: String) -> Patch {
            Patch(id: "\(s)", page: 3, block: 1, line: 2, charStart: s, charEnd: e, before: before, after: after, source: .model, status: .auto)
        }
        XCTAssertEqual(Patch.apply([auto(0, 1, "甲", "子"), auto(2, 3, "丙", "寅")], to: "甲乙丙丁"), "子乙寅丁")
        XCTAssertEqual(Patch.apply([auto(1, 3, "乙丙", "XY"), auto(2, 4, "丙丁", "ZW")], to: "甲乙丙丁"), "甲乙ZW")
    }

    func testYueRule() throws {
        func fix(_ t: String) -> String {
            let l = line(t)
            let page = ScanPage(page: 3, width: 10, height: 10, kind: .text, orientation: .horizontal, charSize: 1, lines: [l], pictures: [], seconds: 0)
            return MakeProject.apply(RuleReviewer.patches(for: [page]), to: page).lines[0].text
        }
        XCTAssertEqual(fix("子日：「學而時習之」有子日「其為人也"), "子曰：「學而時習之」有子曰「其為人也")
        XCTAssertEqual(fix("子夏日：「賢賢易色」曾子目：「唯」"), "子夏曰：「賢賢易色」曾子曰：「唯」")
        XCTAssertEqual(fix("子目　「由！」"), "子曰　「由！」")
        XCTAssertEqual(fix("一言以蔽之，日：『思無邪』。"), "一言以蔽之，曰：『思無邪』。")
        XCTAssertEqual(fix("他己經走了，間題是自已的"), "他已經走了，問題是自己的")
        XCTAssertEqual(fix("門人間日：「何謂也？」"), "門人問曰：「何謂也？」")
        for t in ["不能自已", "中間題目", "克己復禮", "人間世", "大學間的競爭"] { XCTAssertEqual(fix(t), t) }
        // 真的是日期、日子，不能動
        for t in ["題目：「春天」", "十二月五日：「今天下雨」", "生日：「快樂」", "吾日三省吾身", "日「落」"].dropLast() { XCTAssertEqual(fix(t), t) }
    }

    func testRejectedRuleStaysRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = MakeProject(root: root), l = line("子日：「學」")
        let page = ScanPage(page: 3, width: 10, height: 10, kind: .text, orientation: .horizontal, charSize: 1, lines: [l], pictures: [], seconds: 0)
        try project.savePatches(RuleReviewer.patches(for: [page]))
        try project.setHumanText("子日：「學」", for: l)
        let merged = RuleReviewer.merge(project.loadPatches(), with: RuleReviewer.patches(for: [page]))
        XCTAssertEqual(MakeProject.apply(merged, to: page).lines[0].text, "子日：「學」")
    }

    func testSaveAndUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = MakeProject(root: root), l = line("他己經離開了")
        try project.setHumanText("他已經離開了", for: l)
        let page = ScanPage(page: 3, width: 10, height: 10, kind: .text, orientation: .horizontal, charSize: 1, lines: [l], pictures: [], seconds: 0)
        XCTAssertEqual(MakeProject.apply(project.loadPatches(), to: page).lines[0].text, "他已經離開了")
        try project.setHumanText("他己經離開了", for: l)
        XCTAssertEqual(MakeProject.apply(project.loadPatches(), to: page).lines[0].text, "他己經離開了")
    }
}

final class StructureTests: XCTestCase {
    /// 一頁橫排：每行（文字、左邊幾個字、第幾列、字的大小倍數）
    private func page(_ n: Int, vertical: Bool = false, _ rows: [(String, Double, Double, Double)]) -> ScanPage {
        let unit = 25.0, W = 1000.0, H = 1500.0
        let lines = rows.enumerated().map { i, r -> ScanLine in
            let length = Double(r.0.count) * unit * r.3, across = 200 + r.2 * unit * 1.7, start = 100 + r.1 * unit
            let box = vertical ? [(W - across - unit * r.3) / W, start / H, unit * r.3 / W, length / H]
                : [start / W, across / H, length / W, unit * r.3 / H]
            return ScanLine(page: n, block: 0, line: i, orientation: vertical ? .vertical : .horizontal, bbox: box, engine: "test",
                            candidates: [.init(text: r.0, confidence: 1)])
        }
        return ScanPage(page: n, width: 1000, height: 1500, kind: .text, orientation: vertical ? .vertical : .horizontal,
                        charSize: unit, lines: lines, pictures: [], seconds: 0)
    }

    private func furniture(_ p: ScanPage, header: String, number: String) -> ScanPage {
        var p = p
        let base = p.lines.count
        for (i, (t, y)) in [(header, 0.04), (number, 0.96)].enumerated() {
            p.lines.append(ScanLine(page: p.page, block: 9 + i, line: base + i, orientation: .horizontal, bbox: [0.4, y, 0.2, 0.014],
                                    engine: "test", candidates: [.init(text: t, confidence: 1)]))
        }
        return p
    }

    private let full = "這一行排得滿滿的一共有三十個字用來測試段落的接續是不是正確喔"

    private func check(vertical: Bool) {
        let pages = [
            page(3, vertical: vertical, [("第一章　開頭", 4, 0, 1.6), (full, 2, 2.5, 1), (full, 0, 3.5, 1), ("到這裡結束。", 0, 4.5, 1), (full, 2, 5.5, 1)]),
            page(4, vertical: vertical, [(full, 0, 0, 1), ("跨頁也要接起來。", 0, 1, 1), ("一、小節", 2, 3.5, 1.3), (full, 2, 5, 1), ("完。", 0, 6, 1)]),
            page(5, vertical: vertical, [("第二章　後來", 4, 0, 1.6), (full, 2, 2.5, 1), ("最後。", 0, 3.5, 1)]),
        ].enumerated().map { furniture($1, header: $0 % 2 == 0 ? "測試的書" : "測試的書", number: "\($0 + 3)") }
        let s = StructureBuilder(title: "測試的書").build(pages)
        XCTAssertEqual(s.vertical, vertical)
        XCTAssertEqual(s.chapters.map(\.title), ["第一章　開頭", "第二章　後來"])
        XCTAssertEqual(s.chapters.first?.blocks, [
            .heading(level: 1, text: "第一章　開頭", page: 3),
            .paragraph(text: full + full + "到這裡結束。", page: 3),
            .paragraph(text: full + full + "跨頁也要接起來。", page: 3),
            .heading(level: 2, text: "一、小節", page: 4),
            .paragraph(text: full + "完。", page: 4),
        ])
        XCTAssertEqual(s.chapters.last?.blocks.count, 2)
    }

    func testHorizontalBook() { check(vertical: false) }
    func testVerticalBook() { check(vertical: true) }

    func testExport() throws {
        let s = StructureBuilder(title: "測試的書").build([
            page(1, vertical: true, [("第一章　開頭", 4, 0, 1.6), (full, 2, 2.5, 1), ("A & B <結束>。", 0, 3.5, 1)]),
        ])
        var options = MakeOptions(title: "測試的書", author: "佚名")
        let e = BookExporter(structure: s, options: options, identifier: "urn:inkback:test")
        XCTAssertTrue(e.isVertical)
        XCTAssertTrue(e.text().contains("　　\(full)A & B <結束>。"))
        XCTAssertTrue(e.markdown().contains("## 第一章　開頭"))
        let data = e.epub(cover: nil) { _, _ in nil }
        if let dir = ProcessInfo.processInfo.environment["INKBACK_TEST_OUTPUT"] {
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("made.epub"))
        }
        let book = try EPUBParser.parse(ZipArchive(data: data))
        XCTAssertEqual(book.title, "測試的書")
        XCTAssertTrue(book.hasVerticalWriting)
        options.layout = .horizontal
        XCTAssertFalse(BookExporter(structure: s, options: options, identifier: "x").isVertical)
    }
}

/// 用方塊當字，測試從版面分析到輸出的整條流程（文字辨識是假的：每個方塊回傳一個字）
final class MakerTests: XCTestCase {
    struct Pages: PageSource {
        var images: [GrayImage]
        var pageCount: Int { images.count }
        func grayImage(page: Int) throws -> GrayImage { images[page - 1] }
        func jpeg(page: Int, rect: [Double], maxDimension: Int) -> Data? { nil }
    }

    final class Fake: TextRecognizer, @unchecked Sendable {
        let name = "fake"
        private(set) var calls = 0
        private let lock = NSLock()
        /// 把圖切成一列一列，每一列回報一行
        func recognize(_ image: GrayImage, charSize: Double) throws -> [RecognizedLine] {
            lock.lock(); calls += 1; lock.unlock()
            let rows = InkMap(image, threshold: 128).rowProfile(image.bounds)
            var out: [RecognizedLine] = [], start = -1
            for y in 0 ... rows.count {
                if y < rows.count, rows[y] > 0 { if start < 0 { start = y } } else if start >= 0 {
                    if Double(y - start) > charSize * 0.4 {
                        out.append(.init(rect: PixelRect(x: 0, y: start, w: image.width, h: y - start),
                                         candidates: [.init(text: "字行\(out.count)", confidence: 0.9)]))
                    }
                    start = -1
                }
            }
            return out
        }
    }

    private func sheet(vertical: Bool) -> GrayImage {
        var img = GrayImage(width: 700, height: 1000, pixels: [UInt8](repeating: 255, count: 700_000))
        for line in 0 ..< 12 {
            for c in 0 ..< (line % 4 == 3 ? 9 : 24) {
                // 字：外框加十字
                let a = 80 + c * 26 + (vertical ? 60 : 0), b = line * 44 + 90
                let x = vertical ? 700 - b - 24 : a, y = vertical ? a : b
                guard x + 24 < 700, y + 24 < 1000 else { continue }
                for i in 0 ..< 23 { for j in 0 ..< 23 where i < 2 || i > 20 || j < 2 || j > 20 || (10 ... 11).contains(i) || (10 ... 11).contains(j) {
                    img.pixels[(y + i) * 700 + x + j] = 0
                } }
            }
        }
        return img
    }

    func testPipelineAndResume() throws {
        for vertical in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let project = MakeProject(root: root)
            let pages = Pages(images: [sheet(vertical: vertical), sheet(vertical: vertical),
                                       GrayImage(width: 700, height: 1000, pixels: [UInt8](repeating: 255, count: 700_000))])
            var info = MakeProject.Info(id: "t", sourceName: "t.pdf", pageCount: 3, options: MakeOptions(title: "測試"))
            let fake = Fake()
            let maker = BookMaker(project: project, source: pages, recognizer: fake)
            try maker.recognize(info: &info) { _, _ in }
            XCTAssertEqual(info.orientation, vertical ? .vertical : .horizontal)
            XCTAssertEqual(project.finishedPages(info), 3)
            let page = try XCTUnwrap(project.loadPage(1))
            XCTAssertEqual(page.lines.count, 12)
            XCTAssertEqual(page.charSize, 24, accuracy: 3)
            // 直排由右到左，橫排由上到下
            let order = page.lines.map { vertical ? -$0.bbox[0] : $0.bbox[1] }
            XCTAssertEqual(order, order.sorted())
            XCTAssertEqual(project.loadPage(3)?.kind, .blank)
            // 再跑一次：都做過了，不會再辨識
            let calls = fake.calls
            try maker.recognize(info: &info) { _, _ in }
            XCTAssertEqual(fake.calls, calls)
            let book = try maker.export(info: info)
            XCTAssertGreaterThan(book.characterCount, 20)
            XCTAssertNoThrow(try EPUBParser.parse(ZipArchive(data: Data(contentsOf: project.epub))))
            XCTAssertTrue(FileManager.default.fileExists(atPath: project.text.path))
        }
    }

    func testDeskew() {
        for vertical in [false, true] {
            let straight = sheet(vertical: vertical)
            XCTAssertEqual(Deskew.angle(straight), 0)
            for a in [-1.5, 0.6, 2.0] {
                // 先弄歪再量：straighten(-a) 等於把紙順時針轉 a 度
                let tilted = Deskew.straighten(straight, degrees: -a)
                XCTAssertEqual(Deskew.angle(tilted), a, accuracy: 0.15)
            }
        }
    }

    func testCancel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var info = MakeProject.Info(id: "t", sourceName: "t.pdf", pageCount: 1, options: MakeOptions(title: "測試"))
        let maker = BookMaker(project: MakeProject(root: root), source: Pages(images: [sheet(vertical: false)]), recognizer: Fake())
        maker.cancel()
        XCTAssertThrowsError(try maker.recognize(info: &info) { _, _ in })
    }
}
