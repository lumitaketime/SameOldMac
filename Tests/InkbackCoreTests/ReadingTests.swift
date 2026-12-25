import XCTest
@testable import InkbackCore
#if canImport(FoundationXML)
import FoundationXML
#endif

final class ChapterTextTests: XCTestCase {
    private func text(_ body: String) -> ChapterText {
        ChapterText(xhtml: Data("<?xml version=\"1.0\"?>\n<html><head><title>不算</title></head><body class=\"a>b\">\(body)</body>\n</html>\n".utf8))
    }

    private func string(_ c: ChapterText) -> String { String(decoding: c.raw, as: UTF16.self) }

    func testRawTextIsEveryTextNodeInBody() {
        let c = text("\n<h1>學而</h1>\r\n<p>子曰&#xFF1A;&amp;<!-- 不算 --><b title='>'>學</b><![CDATA[<而>]]>&hellip;&unknown;</p>")
        XCTAssertEqual(string(c), "\n學而\n子曰：&學<而>…&unknown;")
    }

    /// 和正式的 XML 解析器比對：範例書每一章都要一字不差
    func testMatchesXMLParserOnSampleBooks() throws {
        final class Collector: NSObject, XMLParserDelegate {
            var inBody = false, out = ""
            func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                if e == "body" { inBody = true }
            }
            func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) { if e == "body" { inBody = false } }
            func parser(_ p: XMLParser, foundCharacters s: String) { if inBody { out += s } }
        }
        for sample in SampleBooks.all() {
            let zip = try ZipArchive(data: sample.data)
            for item in try EPUBParser.parse(zip).spine {
                let data = try zip.data(at: item.path)
                let p = XMLParser(data: data), c = Collector()
                p.delegate = c
                XCTAssertTrue(p.parse())
                XCTAssertEqual(string(ChapterText(xhtml: data)), c.out, "\(sample.title) \(item.path)")
            }
        }
    }

    func testSearchIgnoresCaseWidthRubyAndLineBreaks() throws {
        let c = text("<p>子曰：<ruby>學<rt>ㄒㄩㄝˊ</rt></ruby>而時\n 習之，ＡＢＣ and The Red\n  Book.</p><p>不亦說乎</p>")
        func find(_ q: String) -> [String] {
            c.matches(ChapterText.foldedQuery(q)).map { String(decoding: c.raw[$0.start ..< $0.end], as: UTF16.self) }
        }
        XCTAssertEqual(find("學而時習"), ["學ㄒㄩㄝˊ而時\n 習"])
        XCTAssertEqual(find("abc"), ["ＡＢＣ"])
        XCTAssertEqual(find("the  red book"), ["The Red\n  Book"])
        XCTAssertEqual(find("there"), [])                 // 英文的空白不能忽略
        XCTAssertEqual(find("book.不亦"), [])             // 不跨段落
        XCTAssertEqual(find("ㄒㄩ"), [])                  // 注音不算
        XCTAssertEqual(find("之,"), ["之，"])
        XCTAssertEqual(find("  "), [])
        let m = try XCTUnwrap(c.matches(ChapterText.foldedQuery("時習")).first)
        XCTAssertEqual(c.text(m.start, m.end), "時習")
        let around = c.context(m, before: 3, after: 4)
        XCTAssertEqual([around.before, around.match, around.after], [":學而".replacingOccurrences(of: ":", with: "："), "時習", "之，ＡＢ"])
    }

    func testExcerptAndSurrogates() {
        let c = text("<p>甲𠮷乙</p><p>丙丁</p>")
        XCTAssertEqual(c.excerpt(from: 0), "甲𠮷乙 丙丁")
        XCTAssertEqual(c.text(2, 4), "乙")                 // 切到一半的字不會變成亂碼
        XCTAssertEqual(c.text(0, 99, lineBreaks: true), "甲𠮷乙\n丙丁")
        XCTAssertEqual(c.excerpt(from: 99), "")
    }

    func testSearchWholeBook() throws {
        let sample = SampleBooks.horizontal()
        let zip = try ZipArchive(data: sample.data)
        let texts = BookTexts(paths: try EPUBParser.parse(zip).spine.map(\.path), source: zip)
        let r = texts.search("子曰")
        XCTAssertGreaterThan(r.hits.count, 10)
        XCTAssertFalse(r.truncated)
        XCTAssertEqual(r.hits.map(\.id), Array(r.hits.indices))
        for h in r.hits { XCTAssertEqual(h.match, "子曰") }
        XCTAssertEqual(r.hits.map { [$0.spine, $0.start] }.count, Set(r.hits.map { [$0.spine, $0.start] }).count)
        let few = texts.search("子曰", limit: 5)
        XCTAssertEqual(few.hits.count, 5)
        XCTAssertTrue(few.truncated)
        XCTAssertTrue(texts.search("").hits.isEmpty)
    }

    func testBrokenHTMLDoesNotCrash() {
        for s in ["", "<", "<body", "<body>", "<body><p", "<body>&", "<body>&#xZZ;<", "<body></", "<body><script>if (a<b) {}", "純文字", "<body><![CDATA[x", "<body><!--"] {
            let c = ChapterText(xhtml: Data(s.utf8))
            _ = c.excerpt(from: 0)
            _ = c.matches(ChapterText.foldedQuery("a"))
        }
        XCTAssertEqual(string(ChapterText(xhtml: Data([0xEF, 0xBB, 0xBF] + Array("<body>好</body>".utf8)))), "好")
    }
}

final class ReadingNotesTests: XCTestCase {
    private let words = ChapterText(plain: "子曰學而時習之不亦說乎有朋自遠方來")
    private func cut(_ a: Int, _ b: Int) -> String { words.text(a, b) }

    func testOverlappingHighlightsMerge() throws {
        var n = ReadingNotes()
        let a = try XCTUnwrap(n.highlight(spine: 1, start: 2, end: 5, color: .yellow, chapter: "甲", text: cut))
        n.setNote(" 第一段 \n", a.id)
        let b = try XCTUnwrap(n.highlight(spine: 1, start: 8, end: 11, color: .green, chapter: "甲", text: cut))
        n.setNote("第二段", b.id)
        n.highlight(spine: 2, start: 3, end: 9, color: .blue, chapter: "乙", text: cut)
        XCTAssertEqual(n.highlights.count, 3)
        // 相鄰的不合併
        n.highlight(spine: 1, start: 11, end: 12, color: .blue, chapter: "甲", text: cut)
        XCTAssertEqual(n.highlights.count, 4)
        let m = try XCTUnwrap(n.highlight(spine: 1, start: 4, end: 9, color: .pink, chapter: "甲", text: cut))
        XCTAssertEqual([m.start, m.end], [2, 11])
        XCTAssertEqual(m.id, a.id)
        XCTAssertEqual(m.note, "第一段\n第二段")
        XCTAssertEqual(m.text, "學而時習之不亦說乎")
        XCTAssertEqual(n.highlights.map(\.color), [.pink, .blue, .blue])
        XCTAssertNil(n.highlight(spine: 1, start: 5, end: 5, color: .pink, chapter: "", text: cut))
    }

    func testSaveAndLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Notes/abc.json")
        XCTAssertEqual(try ReadingNotes.load(url), ReadingNotes())
        var n = ReadingNotes()
        n.add(ReadingBookmark(spine: 2, offset: 30, excerpt: "後", chapter: "乙"))
        n.add(ReadingBookmark(spine: 0, offset: 3, excerpt: "前", chapter: "甲"))
        n.highlight(spine: 0, start: 0, end: 2, color: .underline, chapter: "甲", text: cut)
        try n.save(url)
        let back = try ReadingNotes.load(url)
        XCTAssertEqual(back, n)
        XCTAssertEqual(back.bookmarks.map(\.excerpt), ["前", "後"])
        XCTAssertEqual(back.bookmarks(spine: 2, 10 ..< 31).count, 1)
        XCTAssertEqual(back.bookmarks(spine: 2, 10 ..< 30).count, 0)
        n.removeBookmarks(Set(n.bookmarks.map(\.id)))
        n.removeHighlight(n.highlights[0].id)
        try n.save(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testMoverFollowsTheText() {
        func mover(_ a: String, _ b: String) -> TextMover { TextMover(from: Array(a.utf16), to: Array(b.utf16)) }
        let one = mover("他己經離開了那裡", "他已經離開了那裡")
        XCTAssertEqual((0 ... 8).map { one.move($0) }, Array(0 ... 8))
        let insert = mover("子曰學而時習之", "子曰：學而時習之")
        XCTAssertEqual(insert.move(1), 1)
        XCTAssertEqual(insert.move(3), 4)
        XCTAssertEqual(insert.move(7), 8)
        // 剛好在插入的地方：一段的開頭跟著後面的字走，結尾跟著前面的字走
        XCTAssertEqual(insert.move(2), 3)
        XCTAssertEqual(insert.move(2, isEnd: true), 2)
        // 前後各改一處，夾在中間的也要跟著走
        let two = mover("甲乙丙丁一二三四五六七八九十戊己庚", "甲乙Ｘ丙丁一二三四五六七八九十戊庚")
        XCTAssertEqual(two.move(4), 5)
        XCTAssertEqual(two.move(9), 10)
        XCTAssertEqual(mover("", "甲").move(5), 1)
        XCTAssertEqual(mover("", "甲").move(5, isEnd: true), 0)
        XCTAssertEqual(mover("甲乙", "").move(1), 0)
    }

    func testNotesMoveToTheNewBook() throws {
        func book(_ chapters: [String]) throws -> BookTexts {
            var b = EPUBBuilder(identifier: "x", title: "測試", creator: "")
            for (i, c) in chapters.enumerated() { b.chapters.append(.init(fileName: "c\(i).xhtml", title: "第\(i)章", body: "<p>\(c)</p>")) }
            let zip = try ZipArchive(data: b.build())
            return BookTexts(paths: try EPUBParser.parse(zip).spine.map(\.path), source: zip)
        }
        let old = try book(["子曰學而時習之不亦說乎", "有朋自遠方來不亦樂乎人不知而不慍"])
        let new = try book(["子曰：「學而時習之，不亦說乎", "有朋自遠方來，不亦樂乎？人不知而不慍"])
        let hit = try XCTUnwrap(old.search("不亦樂乎").hits.first)
        var n = ReadingNotes()
        n.highlight(spine: hit.spine, start: hit.start, end: hit.end, color: .yellow, chapter: "", text: { old.chapter(hit.spine)!.text($0, $1) })
        n.add(ReadingBookmark(spine: 0, offset: old.search("學而").hits[0].start, excerpt: "", chapter: ""))
        let m = n.moved(by: BookMover(from: old, to: new))
        XCTAssertEqual(m.highlights[0].text, "不亦樂乎")
        XCTAssertEqual(m.highlights[0].start, new.search("不亦樂乎").hits[0].start)
        XCTAssertEqual(m.bookmarks[0].offset, new.search("學而").hits[0].start)
        // 前面多出一章：跟著換章
        let shifted = try book(["序", "子曰學而時習之不亦說乎", "有朋自遠方來不亦樂乎人不知而不慍"])
        XCTAssertEqual(n.moved(by: BookMover(from: old, to: shifted)).highlights[0].spine, 2)
    }
}

final class LineLocatorTests: XCTestCase {
    private func page(_ n: Int, _ lines: [String]) -> ScanPage {
        ScanPage(page: n, width: 1000, height: 1400, kind: .text, orientation: .horizontal, charSize: 30,
                 lines: lines.enumerated().map { i, t in
                     ScanLine(page: n, block: 0, line: i, orientation: .horizontal, bbox: [0.1, 0.1 * Double(i), 0.8, 0.03], engine: "test",
                              candidates: [.init(text: t, confidence: 1)])
                 }, pictures: [], seconds: 0)
    }

    func testFindsTheLine() throws {
        let pages = [page(3, ["論語", "子曰 : 學而時習之,不亦", "說乎有朋自遠方來"]), page(4, ["論語讀本", "不亦樂乎人不知而不慍", "不亦君子乎", "4"])]
        func find(_ before: String, _ text: String, _ after: String) -> String? {
            LineLocator.find(BookPassage(before: before, text: text, after: after, page: 3), pages: pages)?.line
        }
        XCTAssertEqual(find("子曰：", "學而", "時習之，不亦說乎"), "3-0-1")
        XCTAssertEqual(find("學而時習之，不亦", "說", "乎有朋"), "3-0-2")
        // 前文跨頁，中間夾著書眉
        XCTAssertEqual(find("有朋自遠方來", "不亦", "樂乎人不知"), "4-0-1")
        XCTAssertEqual(find("人不知而不慍", "不亦", "君子乎"), "4-0-2")
        XCTAssertEqual(find("", "君子", ""), "4-0-2")
        let place = LineLocator.find(BookPassage(before: "", text: "乎", after: "", page: nil), pages: [pages[1]])
        XCTAssertEqual(place, LineLocator.Place(page: 4, line: "4-0-1", along: 1.0 / 3))
        XCTAssertNil(find("沒有", "這段", "文字"))
    }

    func testUndoHumanText() throws {
        let l = page(1, ["他己經走了末能送他"]).lines[0]
        let auto = Patch(id: "a", page: 1, block: 0, line: 0, charStart: 1, charEnd: 2, before: "己", after: "已", source: .rule, status: .auto)
        let edited = MakeProject.settingHumanText("他已經走了未能送他", for: l, in: [auto])
        let mark = try XCTUnwrap(MakeProject.humanPatch(for: "1-0-0", in: edited))
        XCTAssertEqual(mark.after.last, "未")
        let back = MakeProject.removingHumanText("1-0-0", in: edited)
        XCTAssertEqual(back, [auto])
        XCTAssertEqual(Patch.apply(back, to: l.text), "他已經走了末能送他")
    }
}

final class FileCollectorTests: XCTestCase {
    func testFoldersAreSearched() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for f in ["書/第10冊.pdf", "書/第2冊.PDF", "書/子/小說.epub", "書/解開的.epub/OEBPS/內頁.pdf", "書/.隱藏.pdf", "書/說明.txt", "散文.pdf", "照片.jpg"] {
            let url = root.appendingPathComponent(f)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let c = FileCollector([root.appendingPathComponent("散文.pdf"), root.appendingPathComponent("書"), root.appendingPathComponent("照片.jpg")])
        XCTAssertEqual(c.pdfs.map(\.lastPathComponent), ["散文.pdf", "第2冊.PDF", "第10冊.pdf"])
        XCTAssertEqual(Set(c.books.map(\.lastPathComponent)), ["小說.epub", "解開的.epub", "照片.jpg"])
        XCTAssertTrue(FileCollector([]).isEmpty)
    }
}

final class PageBookTests: XCTestCase {
    func testBook() {
        let b = PageBook.book(title: "老書", author: "", outline: [.init(title: "第一章", level: 0, page: 4), .init(title: "一", level: 1, page: 6)], rightToLeft: true)
        XCTAssertEqual(b.title, "老書")
        XCTAssertEqual(b.pageProgression, .rtl)
        XCTAssertEqual(b.spine.count, 1)
        XCTAssertEqual(b.toc.map { PageBook.page(fragment: $0.fragment) }, [4, 6])
        XCTAssertNil(PageBook.page(fragment: "chapter"))
    }

    func testSearch() {
        let pages = ["子曰學而時習之", "", "不亦說乎。子曰：巧言令色", "子曰"]
        let r = PageBook.search("子曰", pageCount: pages.count) { pages[$0] }
        XCTAssertEqual(r.hits.map(\.start), [0, 2, 3])
        XCTAssertEqual(r.hits.map(\.id), [0, 1, 2])
        XCTAssertFalse(r.truncated)
        XCTAssertTrue(PageBook.search("子曰", pageCount: pages.count, limit: 2) { pages[$0] }.truncated)
        XCTAssertTrue(PageBook.search(" ", pageCount: pages.count) { pages[$0] }.hits.isEmpty)
    }

    func testOptionsRoundTrip() throws {
        let o = PageBookOptions(rightToLeft: true, firstPageAlone: false)
        XCTAssertEqual(try JSONDecoder().decode(PageBookOptions.self, from: JSONEncoder().encode(o)), o)
    }
}
