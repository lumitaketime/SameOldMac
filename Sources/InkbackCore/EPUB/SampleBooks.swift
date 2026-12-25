import Foundation

/// 範例書：第一次打開 App 時放上書架，也給自動測試用。內文是《論語》原文（公有領域）。
public enum SampleBooks {
    public struct Sample {
        public let fileName: String
        public let title: String
        public let data: Data
    }

    public static func all() -> [Sample] {
        [horizontal(), vertical(), illustrated()]
    }

    /// 設定裡「試翻」用的示範書內文：篇名與段落
    public static var demoText: [(title: String, passages: [String])] { Lunyu.selected.map { ($0.name, $0.passages) } }

    /// 寫到資料夾，回傳檔案位置
    @discardableResult
    public static func write(to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try all().map { s in
            let url = directory.appendingPathComponent(s.fileName)
            try s.data.write(to: url, options: .atomic)
            return url
        }
    }

    static let baseCSS = """
    body { font-family: "Songti TC", "Noto Serif TC", serif; line-height: 1.8; text-align: justify; }
    h1 { font-size: 1.5em; font-weight: 600; margin: 0 0 1.2em; text-align: center; letter-spacing: 0.1em; }
    p { margin: 0 0 0.8em; text-indent: 2em; }
    p.note { text-indent: 0; font-size: 0.85em; color: #6e6e73; }
    figure { margin: 1em 0; text-align: center; }
    figure img, figure svg { max-width: 100%; height: auto; }
    figcaption { font-size: 0.85em; color: #6e6e73; margin-top: 0.4em; text-indent: 0; }
    """

    static func passages(_ list: [String], idPrefix: String) -> String {
        list.enumerated().map { i, t in "<p id=\"\(idPrefix)\(i + 1)\">\(XML.text(t))</p>" }.joined(separator: "\n")
    }

    // MARK: 橫排

    public static func horizontal() -> Sample {
        var b = EPUBBuilder(identifier: "urn:inkback:sample:lunyu-horizontal", title: "論語選讀（橫排）", creator: "孔子弟子及再傳弟子")
        b.css = baseCSS
        b.chapters.append(EPUBBuilder.Chapter(fileName: "intro.xhtml", title: "說明", body: """
        <h1>說明</h1>
        <p class="note">這是 Inkback 的範例書，用來試排版與翻頁。內文選自《論語》原文。</p>
        <p class="note">試試看：點頁面左右邊緣或按方向鍵翻頁；點頁面中間顯示工具列；按工具列的「Aa」換字級、字型、背景；按「目錄」跳到各篇。</p>
        """))
        for (i, pian) in Lunyu.selected.enumerated() {
            let prefix = "s\(i + 1)p"
            let sections: [(title: String, fragment: String)] = pian.passages.count > 3
                ? [(String(pian.passages[3].prefix(12)) + "……", "\(prefix)4")] : []
            b.chapters.append(EPUBBuilder.Chapter(
                fileName: String(format: "ch%02d.xhtml", i + 1), title: pian.name,
                body: "<h1>\(XML.text(pian.name))</h1>\n" + passages(pian.passages, idPrefix: prefix),
                sections: sections))
        }
        return Sample(fileName: "論語選讀（橫排）.epub", title: b.title, data: b.build())
    }

    // MARK: 直排

    public static func vertical() -> Sample {
        var b = EPUBBuilder(identifier: "urn:inkback:sample:lunyu-vertical", title: "論語選讀（直排）", creator: "孔子弟子及再傳弟子")
        b.vertical = true
        b.css = """
        html { writing-mode: vertical-rl; -webkit-writing-mode: vertical-rl; }
        body { font-family: "Songti TC", "Noto Serif TC", serif; line-height: 1.9; text-align: justify; }
        h1 { font-size: 1.5em; font-weight: 600; margin: 0 0 1.2em; letter-spacing: 0.1em; }
        p { margin: 0 0 0 0.6em; text-indent: 2em; }
        p.note { text-indent: 0; font-size: 0.85em; color: #6e6e73; }
        """
        b.chapters.append(EPUBBuilder.Chapter(fileName: "intro.xhtml", title: "說明", body: """
        <h1>說明</h1>
        <p class="note">這是直排的範例書：由右往左翻，按「←」是下一頁。</p>
        <p class="note">標點依臺灣習慣：，。、置中；引號、括號、破折號、刪節號轉成直式。請看「標點測試」一章。</p>
        """))
        b.chapters.append(EPUBBuilder.Chapter(fileName: "punct.xhtml", title: "標點測試",
                                              body: "<h1>標點測試</h1>\n" + passages(Lunyu.punctuationTest, idPrefix: "t")))
        for (i, pian) in Lunyu.selected.enumerated() {
            b.chapters.append(EPUBBuilder.Chapter(
                fileName: String(format: "ch%02d.xhtml", i + 1), title: pian.name,
                body: "<h1>\(XML.text(pian.name))</h1>\n" + passages(pian.passages, idPrefix: "s\(i + 1)p")))
        }
        return Sample(fileName: "論語選讀（直排）.epub", title: b.title, data: b.build())
    }

    // MARK: 插圖與長目錄

    public static func illustrated() -> Sample {
        var b = EPUBBuilder(identifier: "urn:inkback:sample:lunyu-illustrated", title: "論語二十篇（插圖與長目錄）", creator: "孔子弟子及再傳弟子")
        b.css = baseCSS
        b.images.append(EPUBBuilder.Resource(fileName: "cover.png", mediaType: "image/png", data: coverPNG()))
        b.images.append(EPUBBuilder.Resource(fileName: "gradient.png", mediaType: "image/png", data: gradientPNG()))
        b.coverImage = "cover.png"

        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 240" width="400" height="240" role="img" aria-label="二十篇的分布">
          <rect x="0" y="0" width="400" height="240" fill="#f4efe6"/>
          \((0 ..< 20).map { i in
              let h = 30 + (i * 37 % 150)
              return "<rect x=\"\(14 + i * 19)\" y=\"\(210 - h)\" width=\"14\" height=\"\(h)\" fill=\"\(i < 10 ? "#a0522d" : "#4f6d7a")\"/>"
          }.joined(separator: "\n  "))
          <line x1="10" y1="210" x2="390" y2="210" stroke="#333" stroke-width="1.5"/>
        </svg>
        """

        for (i, item) in Lunyu.openings.enumerated() {
            var body = "<h1>\(XML.text(item.name))</h1>\n<p id=\"o\(i + 1)\">\(XML.text(item.passage))</p>"
            if i == 0 {
                body += "\n<figure id=\"fig1\">\(svg)<figcaption>圖一　向量圖（SVG）：二十篇的示意長條圖</figcaption></figure>"
            }
            if i == 9 {
                body += "\n<figure id=\"fig2\"><img src=\"../images/gradient.png\" alt=\"漸層測試圖\"/><figcaption>圖二　點陣圖（PNG）：漸層與格線，檢查圖片有沒有變形</figcaption></figure>"
            }
            b.chapters.append(EPUBBuilder.Chapter(fileName: String(format: "p%02d.xhtml", i + 1), title: item.name, body: body))
        }
        b.tocGroups = [
            EPUBBuilder.TOCGroup(title: "上論（第一至第十篇）", chapters: 0 ..< 10),
            EPUBBuilder.TOCGroup(title: "下論（第十一至第二十篇）", chapters: 10 ..< 20),
        ]
        return Sample(fileName: "論語二十篇（插圖與長目錄）.epub", title: b.title, data: b.build())
    }

    static func coverPNG() -> Data {
        // 400×600 的封面：深藍底、米色框、中間一個圓
        PNGWriter.rgb(width: 400, height: 600) { x, y in
            let dx = Double(x - 200), dy = Double(y - 280)
            let d = (dx * dx + dy * dy).squareRoot()
            let frame = (x >= 26 && x < 32) || (x >= 368 && x < 374) || (y >= 26 && y < 32) || (y >= 568 && y < 574)
            if frame, x >= 26, x < 374, y >= 26, y < 574 { return (236, 222, 196) }
            if d < 100, d > 93 { return (236, 222, 196) }
            if d < 86 { return (176, 64, 48) }
            return (28, 44, 72)
        }
    }

    static func gradientPNG() -> Data {
        PNGWriter.rgb(width: 480, height: 320) { x, y in
            if x % 40 == 0 || y % 40 == 0 { return (60, 60, 60) }
            return (UInt8(x * 255 / 479), UInt8(y * 255 / 319), 160)
        }
    }
}
