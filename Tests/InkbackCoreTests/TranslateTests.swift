@testable import InkbackCore
import XCTest

final class MarkupTextTests: XCTestCase {
    private func units(_ s: String) -> [String] {
        let m = MarkupText(s)
        return m.units().map { m.coded($0).text }
    }

    func testScanKeepsEverything() {
        let s = """
        <?xml version="1.0"?><!DOCTYPE html [<!ENTITY a "b>c">]><html><head><style>p > a { content: "<p>" }</style><script>if (a < b) { }</script></head>
        <body><!-- 註解 <p> --><p title="a > b" class='x'>一 &lt; 二</p><svg><g><text>圖</text></g></svg><br/>3 < 4</body></html>
        """
        let m = MarkupText(s)
        XCTAssertEqual(m.string, s)
        XCTAssertEqual(m.units().map { String(m.plain($0)) }, ["一 < 二"])
    }

    func testUnits() {
        XCTAssertEqual(units("<body><h1>第一章</h1><p>甲<b>乙</b>丙</p><ul><li><a href=\"x\">丁</a></li></ul></body>"), ["第一章", "甲<g1>乙</g1>丙", "丁"])
        // 註腳號碼、圖片是一個東西；包住整段的標籤不算；一行一個 <br/>
        XCTAssertEqual(units("<p><span class=\"a\">有註<sup><a href=\"#n1\">[1]</a></sup>的字</span></p>"), ["有註<x1/>的字"])
        XCTAssertEqual(units("<p>第一行<br/>第二行<br/>123<br/>第三行</p>"), ["第一行", "第二行", "第三行"])
        // 標籤跨過換行：從那裡斷開
        XCTAssertEqual(units("<p><b>粗一<br/>粗二</b>細</p>"), ["粗一", "粗二", "細"])
        XCTAssertEqual(units("<p><ruby>漢<rt>ㄏㄢˋ</rt></ruby>字</p>"), ["漢字"])
        XCTAssertEqual(units("<p><a id=\"p12\"></a>開頭有錨點</p>"), ["開頭有錨點"])
    }

    func testDecodeAnswer() {
        let m = MarkupText("<p>他说<b class=\"k\">很好</b><img src=\"a.png\"/>，走了<sup>1</sup>。</p>")
        let u = m.units()[0], c = m.coded(u)
        XCTAssertEqual(c.text, "他说<g1>很好</g1><x2/>，走了<x3/>。")
        func put(_ s: String, strict: Bool = true) -> String? { MarkupText.decoded(s, c, strict: strict) }
        XCTAssertEqual(put("He said <g1>fine</g1><x2/> & left<x3/>."), "He said <b class=\"k\">fine</b><img src=\"a.png\"/> &amp; left<sup>1</sup>.")
        XCTAssertNil(put("He said fine<x2/> and left<x3/>."))
        XCTAssertNil(put("He said <g1>fine<x2/> and left<x3/>."))
        XCTAssertEqual(put("He said <g1>fine and left<x9/>.", strict: false), "He said <b class=\"k\">fine and left.</b><img src=\"a.png\"/><sup>1</sup>")
    }

    func testAttributes() {
        XCTAssertEqual(MarkupText.attribute("lang", in: "<html xml:lang=\"zh\" lang='zh-CN'>"), "zh-CN")
        XCTAssertEqual(MarkupText.setting("xml:lang", to: "en", in: "<html xml:lang=\"zh\" lang='zh-CN'>"), "<html xml:lang=\"en\" lang='zh-CN'>")
        XCTAssertNil(MarkupText.attribute("alt", in: "<img src=\"alt=1\"/>"))
    }
}

final class TranslateTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-tr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// 自己寫的簡體小書
    private func book(vertical: Bool = false) throws -> URL {
        var z = ZipWriter()
        z.add(path: "mimetype", string: "application/epub+zip")
        z.add(path: "META-INF/container.xml", string: #"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/a.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#)
        z.add(path: "OEBPS/a.opf", string: """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">book-1</dc:identifier><dc:title>山里的钟声</dc:title><dc:creator>范文同</dc:creator><dc:language>zh-CN</dc:language>
        <meta property="dcterms:modified">2020-01-01T00:00:00Z</meta></metadata>
        <manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="css" href="s.css" media-type="text/css"/><item id="img" href="i.png" media-type="image/png"/></manifest>
        <spine toc="ncx"\(vertical ? " page-progression-direction=\"rtl\"" : "")><itemref idref="c1"/><itemref idref="c2"/></spine></package>
        """)
        z.add(path: "OEBPS/c1.xhtml", string: """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN"><head><title>山里的钟声</title><link rel="stylesheet" href="s.css"/></head>
        <body><h1 id="h">第一章　钟楼</h1><p>他的头<b>发</b>白了，后来只剩下一只钟。<a href="c2.xhtml#n">[1]</a></p><p>“这里没有面条。”&nbsp;他说。</p><p><img src="i.png" alt="钟楼的照片"/></p></body></html>
        """)
        z.add(path: "OEBPS/c2.xhtml", string: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>注释</title></head><body><p id=\"n\">皇后与王后的区别。</p></body></html>")
        z.add(path: "OEBPS/nav.xhtml", string: "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><body><nav epub:type=\"toc\"><ol><li><a href=\"c1.xhtml\">第一章　钟楼</a></li><li><a href=\"c2.xhtml\">注释</a></li></ol></nav></body></html>")
        z.add(path: "OEBPS/toc.ncx", string: "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\"><head><meta name=\"dtb:uid\" content=\"book-1\"/></head><docTitle><text>山里的钟声</text></docTitle><navMap><navPoint id=\"a\"><navLabel><text>注释</text></navLabel><content src=\"c2.xhtml\"/></navPoint></navMap></ncx>")
        z.add(path: "OEBPS/s.css", string: "@font-face { font-family: x; src: url(x.ttf) }\np { font-family: x, serif;\(vertical ? " -epub-writing-mode: vertical-rl; writing-mode: vertical-rl;" : "") }")
        z.add(path: "OEBPS/i.png", data: Data([1, 2, 3]))
        let u = folder.appendingPathComponent("\(UUID().uuidString).epub")
        try z.finish().write(to: u)
        return u
    }

    private func text(_ z: ZipArchive, _ path: String) throws -> String { String(decoding: try z.contents(of: "OEBPS/" + path), as: UTF8.self) }

    func testConvertOnDevice() throws {
        let source = try book()
        let before = try Data(contentsOf: source)
        XCTAssertEqual(try BookTranslator.script(of: source), .simplified)
        XCTAssertEqual(try BookTranslator.method(TranslateOptions(), from: .simplified), .convert)
        XCTAssertThrowsError(try BookTranslator.method(TranslateOptions(), from: .traditional)) { XCTAssertEqual($0 as? TranslateError, .nothingToDo("繁體中文")) }
        XCTAssertThrowsError(try BookTranslator.method(TranslateOptions(target: .english), from: .simplified))
        let r = try BookTranslator.convert(epub: source, options: TranslateOptions())
        XCTAssertEqual(r.title, "山裡的鐘聲")
        XCTAssertEqual(try Data(contentsOf: source), before, "原書不能動")

        let z = try ZipArchive(data: r.epub)
        XCTAssertEqual(z.entries.first?.path, "mimetype")
        let c1 = try text(z, "c1.xhtml")
        XCTAssertTrue(c1.contains("他的頭<b>髮</b>白了，後來只剩下一隻鐘。<a href=\"c2.xhtml#n\">[1]</a>"), c1)
        XCTAssertTrue(c1.contains("「這裡沒有麵條。」&nbsp;他說。"))
        XCTAssertTrue(c1.contains("alt=\"鐘樓的照片\"") && c1.contains("xml:lang=\"zh-Hant-TW\"") && c1.contains("第一章　鐘樓"))
        XCTAssertTrue(try text(z, "c2.xhtml").contains("lang=\"zh-Hant-TW\"") && text(z, "c2.xhtml").contains("皇后與王后的區別"))
        XCTAssertFalse(try text(z, "s.css").contains("@font-face"))
        XCTAssertEqual(try z.contents(of: "OEBPS/i.png"), Data([1, 2, 3]))
        let b = try EPUBParser.parse(z)
        XCTAssertEqual(b.title, "山裡的鐘聲")
        XCTAssertEqual(b.creators, ["范文同"])
        XCTAssertEqual(b.language, "zh-Hant-TW")
        XCTAssertEqual(b.toc.map(\.title), ["第一章 鐘樓", "註釋"])
        XCTAssertNotEqual(b.identifier, "book-1")
        XCTAssertTrue(try text(z, "toc.ncx").contains("content=\"\(b.identifier ?? "?")\""))
        XCTAssertFalse(try text(z, "a.opf").contains("2020-01-01"))
    }

    /// 假的譯者：每一段加上「EN:」，記號留著
    private final class FakeAI: AIService, @unchecked Sendable {
        let choice = AIChoice(provider: .claude, model: "opus")
        let parallel = 2
        var failAfter = Int.max
        /// 第一次故意弄丟記號的段落
        var clumsy = false
        var hopeless: String?
        private(set) var asked: [AIRequest] = []
        private let lock = NSLock()

        func ask(_ r: AIRequest) throws -> AIReply {
            lock.lock()
            asked.append(r)
            let n = asked.count
            lock.unlock()
            if n > failAfter { throw AIError.limit(.claude, "") }
            let lines = r.prompt.split(separator: "\n").compactMap { l -> (Int, String)? in
                let p = l.split(separator: "\t", maxSplits: 1)
                return p.count == 2 ? Int(p[0]).map { ($0, String(p[1])) } : nil
            }
            let json: [String: Any]
            if r.system.contains("校對員") {
                json = ["fixes": lines.filter { $0.1.contains("一隻鐘") }.map { ["id": $0.0, "before": "隻", "after": "只"] as [String: Any] }
                    + [["id": 1, "before": "他", "after": "她"], ["id": 99, "before": "後", "after": "后"]]]
            } else {
                let again = r.prompt.contains("上一次的回答")
                json = ["items": lines.compactMap { i, s -> [String: Any]? in
                    if let h = hopeless, s.contains(h) { return nil }
                    var t = "EN: " + s
                    if clumsy, !again, s.contains("<g1>") { t = t.replacingOccurrences(of: "<g1>", with: "") }
                    return ["id": i, "text": t]
                }, "names": [["source": "范文同", "target": "Fan Li"]]]
            }
            return AIReply(json: try JSONSerialization.data(withJSONObject: json), usage: AIUsage(input: 10, output: 5), model: "claude-opus-5-6")
        }

        func cancel() {}
    }

    func testCheckAfterConverting() throws {
        let o = TranslateOptions(ai: AIChoice(provider: .claude, model: "opus"))
        let (t, info) = try BookTranslator.create(in: folder, epub: try book(), bookID: "b", title: "山里的钟声", options: o, method: try BookTranslator.method(o, from: .simplified))
        XCTAssertEqual(info.method, .convertAndCheck)
        let ai = FakeAI()
        let report = try t.run(service: ai) { _, _ in }
        XCTAssertNil(report.error)
        XCTAssertEqual(report.done, report.total)
        let r = try t.makeBook()
        XCTAssertEqual(r.fixed, 1, "「他→她」不是簡繁的差別，要丟掉")
        XCTAssertTrue(try text(ZipArchive(data: r.epub), "c1.xhtml").contains("一只鐘。<a"))
        XCTAssertEqual(BookTranslator.message(r, info.method), "Claude Opus 5.6 檢查後改了 1 處（用了 15 token）")
    }

    func testTranslateStopsAndContinues() throws {
        let o = TranslateOptions(target: .english, ai: AIChoice(provider: .claude, model: "opus"))
        let (t, info) = try BookTranslator.create(in: folder, epub: try book(vertical: true), bookID: "b", title: "山里的钟声", options: o, method: try BookTranslator.method(o, from: .simplified))
        t.batchCharacters = 12
        t.retryDelays = [0]
        let ai = FakeAI()
        ai.clumsy = true
        ai.hopeless = "这里没有"
        ai.failAfter = 2
        XCTAssertEqual(try t.run(service: ai) { _, _ in }.error, .limit(.claude, ""))
        let before = ai.asked.count
        ai.failAfter = .max
        let again = BookTranslator(folder: t.folder)
        again.retryDelays = [0]
        let report = try again.run(service: ai) { _, _ in }
        XCTAssertNil(report.error)
        XCTAssertFalse(ai.asked[before...].contains { $0.prompt.contains("\t山里的钟声") }, "做好的不能重問")
        XCTAssertTrue(ai.asked.contains { $0.prompt.contains("范文同 → Fan Li") } == false, "這一批沒有出現的名字不用附")

        let r = try again.makeBook()
        XCTAssertEqual(r.title, "EN: 山里的钟声")
        XCTAssertEqual(r.kept, 1)
        XCTAssertEqual(r.models, ["Claude Opus 5.6"])
        let z = try ZipArchive(data: r.epub)
        let c1 = try text(z, "c1.xhtml")
        XCTAssertTrue(c1.contains("EN: 他的头<b>发</b>白了") && c1.contains("<a href=\"c2.xhtml#n\">[1]</a></p>"), c1)
        XCTAssertTrue(c1.contains("“这里没有面条。”"), "答不好的保留原文")
        XCTAssertTrue(c1.contains("xml:lang=\"en\""))
        XCTAssertFalse(try text(z, "s.css").contains("vertical"))
        let b = try EPUBParser.parse(z)
        XCTAssertEqual(b.language, "en")
        XCTAssertEqual(b.creators, ["Fan Li"])
        XCTAssertEqual(b.pageProgression, .ltr)
        XCTAssertEqual(b.toc.map(\.title), ["EN: 第一章 钟楼", "EN: 注释"])
        XCTAssertTrue(try text(z, "a.opf").contains("Claude Opus 5.6（AI 翻譯）"))
        XCTAssertTrue(BookTranslator.message(r, info.method).hasPrefix("由 Claude Opus 5.6 翻譯，1 段 AI 答不好，保留原文"))
    }

    func testApplyOnlyVariants() {
        XCTAssertEqual(BookTranslator.apply("隻", "只", to: "一隻鐘"), "一只鐘")
        XCTAssertNil(BookTranslator.apply("隻", "只", to: "一隻鐘和一隻貓"), "出現兩次")
        XCTAssertNil(BookTranslator.apply("鐘", "錶", to: "一隻鐘"))
        XCTAssertNil(BookTranslator.apply("後來", "後", to: "後來"))
    }
}
