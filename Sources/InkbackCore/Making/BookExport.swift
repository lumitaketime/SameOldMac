import Foundation

/// M8：輸出 EPUB、純文字、Markdown
public struct BookExporter {
    public var structure: BookStructure
    public var options: MakeOptions
    public var identifier: String

    public init(structure: BookStructure, options: MakeOptions, identifier: String) {
        self.structure = structure
        self.options = options
        self.identifier = identifier
    }

    public var isVertical: Bool {
        switch options.layout {
        case .auto: return structure.vertical
        case .vertical: return true
        case .horizontal: return false
        }
    }

    // MARK: - 純文字

    public func text() -> String {
        var out = options.title + "\n"
        if !options.author.isEmpty { out += options.author + "\n" }
        for c in structure.chapters where !isOnlyCover(c) {
            out += "\n\n"
            if case .heading? = c.blocks.first {} else if structure.chapters.count > 1 { out += c.title + "\n\n" }
            for b in c.blocks {
                switch b {
                case .heading(_, let t, _): out += t + "\n\n"
                case .paragraph(let t, _): out += "　　" + t + "\n"
                case .picture(let p, _): out += "［圖：第 \(p) 頁］\n"
                }
            }
        }
        return out
    }

    public func markdown() -> String {
        var out = "# \(options.title)\n"
        if !options.author.isEmpty { out += "\n\(options.author)\n" }
        for c in structure.chapters where !isOnlyCover(c) {
            if case .heading? = c.blocks.first {} else if structure.chapters.count > 1 { out += "\n## \(c.title)\n" }
            for b in c.blocks {
                switch b {
                case .heading(let level, let t, _): out += "\n\(String(repeating: "#", count: level + 1)) \(t)\n"
                case .paragraph(let t, _): out += "\n\(escape(t))\n"
                case .picture(let p, _): out += "\n*［圖：第 \(p) 頁］*\n"
                }
            }
        }
        return out
    }

    /// 只有封面圖的「書前」
    private func isOnlyCover(_ c: BookStructure.Chapter) -> Bool {
        c.blocks.allSatisfy { if case .picture(firstPage, _) = $0 { return true } else { return false } }
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - EPUB

    /// images：取得某一頁某個範圍的 JPEG；cover：封面 JPEG
    public func epub(cover: Data?, image: (Int, [Double]) -> Data?, modified: Date = Date()) -> Data {
        var b = EPUBBuilder(identifier: identifier, title: options.title,
                            creator: options.author.isEmpty ? "佚名" : options.author)
        b.vertical = isVertical
        b.css = Self.css(vertical: isVertical)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        b.modified = f.string(from: modified)
        if let cover {
            b.images.append(.init(fileName: "cover.jpg", mediaType: "image/jpeg", data: cover))
            b.coverImage = "cover.jpg"
            b.chapters.append(.init(fileName: "cover.xhtml", title: "封面",
                                    body: "<div class=\"cover\"><img src=\"../images/cover.jpg\" alt=\"封面\"/></div>"))
        }
        var pictureCount = 0
        for (i, c) in structure.chapters.enumerated() {
            var body = "", sections: [(title: String, fragment: String)] = []
            if case .heading? = c.blocks.first {} else if structure.chapters.count > 1, c.title != "書前" {
                body += "<h1>\(XML.text(c.title))</h1>\n"
            }
            for (k, block) in c.blocks.enumerated() {
                let id = "b\(i + 1)-\(k + 1)"
                switch block {
                case .heading(let level, let t, _):
                    body += "<h\(level) id=\"\(id)\">\(XML.text(t))</h\(level)>\n"
                    if level > 1 { sections.append((t, id)) }
                case .paragraph(let t, let p):
                    body += "<p id=\"\(id)\" data-page=\"\(p)\">\(XML.text(t))</p>\n"
                case .picture(let p, let rect):
                    // 第一頁已經當封面
                    if p == firstPage, cover != nil, rect == [0, 0, 1, 1] || i == 0 && k == 0 { continue }
                    guard let data = image(p, rect) else { continue }
                    pictureCount += 1
                    let name = String(format: "p%04d-%d.jpg", p, pictureCount)
                    b.images.append(.init(fileName: name, mediaType: "image/jpeg", data: data))
                    body += "<figure id=\"\(id)\"><img src=\"../images/\(name)\" alt=\"第 \(p) 頁的圖\"/></figure>\n"
                }
            }
            if body.isEmpty { continue }
            b.chapters.append(.init(fileName: String(format: "ch%03d.xhtml", i + 1), title: c.title, body: body, sections: sections))
        }
        return b.build()
    }

    private var firstPage: Int { options.firstPage ?? 1 }

    static func css(vertical: Bool) -> String {
        var s = """
        body { font-family: "Songti TC", "Noto Serif TC", serif; line-height: 1.8; text-align: justify; }
        h1 { font-size: 1.5em; font-weight: 600; margin: 0 0 1.2em; text-align: center; letter-spacing: 0.08em; }
        h2 { font-size: 1.2em; font-weight: 600; margin: 1.2em 0 0.8em; }
        p { margin: 0 0 0.5em; text-indent: 2em; }
        figure { margin: 1em 0; text-align: center; }
        figure img { max-width: 100%; height: auto; }
        .cover { text-align: center; }
        .cover img { max-width: 100%; max-height: 100%; }

        """
        if vertical {
            s += """
            html.vrtl { writing-mode: vertical-rl; -webkit-writing-mode: vertical-rl; -epub-writing-mode: vertical-rl; }
            .vrtl h1 { margin: 0 0 0 1.2em; text-align: left; }
            .vrtl h2 { margin: 0 0.8em 0 0.8em; }
            .vrtl p { margin: 0 0 0 0.3em; }
            .vrtl figure { margin: 0 1em; }

            """
        }
        return s
    }
}
