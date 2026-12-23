import Foundation

/// 產生 EPUB 3（同時附 EPUB 2 的 NCX 目錄）。範例書和之後的製書輸出（M8）共用。
public struct EPUBBuilder {
    public struct Chapter {
        public var fileName: String
        public var title: String
        /// `<body>` 裡面的 XHTML
        public var body: String
        /// 目錄裡這一章底下的小節：標題與錨點
        public var sections: [(title: String, fragment: String)]

        public init(fileName: String, title: String, body: String, sections: [(title: String, fragment: String)] = []) {
            self.fileName = fileName
            self.title = title
            self.body = body
            self.sections = sections
        }
    }

    public struct Resource {
        public var fileName: String
        public var mediaType: String
        public var data: Data
        public init(fileName: String, mediaType: String, data: Data) {
            self.fileName = fileName
            self.mediaType = mediaType
            self.data = data
        }
    }

    /// 目錄分組：沒有自己的頁面，底下是幾章
    public struct TOCGroup {
        public var title: String
        public var chapters: Range<Int>
        public init(title: String, chapters: Range<Int>) {
            self.title = title
            self.chapters = chapters
        }
    }

    public var identifier: String
    public var title: String
    public var creator: String
    public var language: String = "zh-Hant-TW"
    public var vertical: Bool = false
    public var css: String = ""
    public var chapters: [Chapter] = []
    public var images: [Resource] = []
    public var coverImage: String?
    public var tocGroups: [TOCGroup] = []
    public var modified: String = "2026-01-01T00:00:00Z"

    public init(identifier: String, title: String, creator: String) {
        self.identifier = identifier
        self.title = title
        self.creator = creator
    }

    public func build() -> Data {
        var zip = ZipWriter()
        zip.add(path: "mimetype", string: "application/epub+zip")
        zip.add(path: "META-INF/container.xml", string: """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """)
        zip.add(path: "OEBPS/content.opf", string: opf())
        zip.add(path: "OEBPS/nav.xhtml", string: nav())
        zip.add(path: "OEBPS/toc.ncx", string: ncx())
        zip.add(path: "OEBPS/style.css", string: css)
        for c in chapters {
            zip.add(path: "OEBPS/text/\(c.fileName)", string: xhtml(title: c.title, body: c.body, cssHref: "../style.css"))
        }
        for r in images {
            zip.add(path: "OEBPS/images/\(r.fileName)", data: r.data)
        }
        return zip.finish()
    }

    // MARK: -

    private func opf() -> String {
        var items = """
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="css" href="style.css" media-type="text/css"/>

        """
        for (i, c) in chapters.enumerated() {
            let svg = c.body.contains("<svg") ? " properties=\"svg\"" : ""
            items += "    <item id=\"c\(i + 1)\" href=\"text/\(XML.attr(c.fileName))\" media-type=\"application/xhtml+xml\"\(svg)/>\n"
        }
        for (i, r) in images.enumerated() {
            let cover = r.fileName == coverImage ? " properties=\"cover-image\"" : ""
            items += "    <item id=\"img\(i + 1)\" href=\"images/\(XML.attr(r.fileName))\" media-type=\"\(r.mediaType)\"\(cover)/>\n"
        }
        let coverMeta = coverImage.flatMap { name in images.firstIndex { $0.fileName == name } }
            .map { "    <meta name=\"cover\" content=\"img\($0 + 1)\"/>\n" } ?? ""
        let spine = chapters.indices.map { "    <itemref idref=\"c\($0 + 1)\"/>" }.joined(separator: "\n")
        let ppd = vertical ? " page-progression-direction=\"rtl\"" : ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="\(language)">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">\(XML.text(identifier))</dc:identifier>
            <dc:title>\(XML.text(title))</dc:title>
            <dc:creator>\(XML.text(creator))</dc:creator>
            <dc:language>\(language)</dc:language>
            <meta property="dcterms:modified">\(modified)</meta>
        \(coverMeta)  </metadata>
          <manifest>
        \(items)  </manifest>
          <spine toc="ncx"\(ppd)>
        \(spine)
          </spine>
        </package>
        """
    }

    private func nav() -> String {
        func chapterItem(_ i: Int, indent: String) -> String {
            let c = chapters[i]
            var s = "\(indent)<li><a href=\"text/\(XML.attr(c.fileName))\">\(XML.text(c.title))</a>"
            if !c.sections.isEmpty {
                s += "\n\(indent)  <ol>\n"
                for sec in c.sections {
                    s += "\(indent)    <li><a href=\"text/\(XML.attr(c.fileName))#\(XML.attr(sec.fragment))\">\(XML.text(sec.title))</a></li>\n"
                }
                s += "\(indent)  </ol>\n\(indent)"
            }
            return s + "</li>\n"
        }
        var list = ""
        if tocGroups.isEmpty {
            for i in chapters.indices { list += chapterItem(i, indent: "      ") }
        } else {
            for g in tocGroups {
                list += "      <li><span>\(XML.text(g.title))</span>\n        <ol>\n"
                for i in g.chapters { list += chapterItem(i, indent: "          ") }
                list += "        </ol>\n      </li>\n"
            }
        }
        return xhtml(title: "目錄", body: """
        <nav epub:type="toc" id="toc">
          <h1>目錄</h1>
          <ol>
        \(list)    </ol>
        </nav>
        """, cssHref: "style.css")
    }

    private func ncx() -> String {
        var order = 0
        var nid = 0
        func nextID() -> String { nid += 1; return "np\(nid)" }
        func point(_ title: String, _ src: String) -> String {
            order += 1
            return "<navPoint id=\"\(nextID())\" playOrder=\"\(order)\"><navLabel><text>\(XML.text(title))</text></navLabel><content src=\"\(XML.attr(src))\"/></navPoint>"
        }
        // 指到同一個位置的項目，playOrder 要相同（分組和它底下第一章）
        func chapterPoint(_ i: Int, sharedOrder: Int? = nil) -> String {
            let c = chapters[i]
            let mine: Int
            if let shared = sharedOrder { mine = shared } else { order += 1; mine = order }
            let subs = c.sections.map { point($0.title, "text/\(c.fileName)#\($0.fragment)") }.joined()
            return "<navPoint id=\"\(nextID())\" playOrder=\"\(mine)\"><navLabel><text>\(XML.text(c.title))</text></navLabel><content src=\"text/\(XML.attr(c.fileName))\"/>\(subs)</navPoint>"
        }
        var points = ""
        if tocGroups.isEmpty {
            for i in chapters.indices { points += chapterPoint(i) + "\n" }
        } else {
            for g in tocGroups {
                let first = chapters[g.chapters.lowerBound]
                order += 1
                let groupOrder = order
                let groupID = nextID()
                let inner = g.chapters.map { chapterPoint($0, sharedOrder: $0 == g.chapters.lowerBound ? groupOrder : nil) }.joined()
                points += "<navPoint id=\"\(groupID)\" playOrder=\"\(groupOrder)\"><navLabel><text>\(XML.text(g.title))</text></navLabel><content src=\"text/\(XML.attr(first.fileName))\"/>\(inner)</navPoint>\n"
            }
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head><meta name="dtb:uid" content="\(XML.attr(identifier))"/></head>
          <docTitle><text>\(XML.text(title))</text></docTitle>
          <navMap>
        \(points)  </navMap>
        </ncx>
        """
    }

    private func xhtml(title: String, body: String, cssHref: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="\(language)" xml:lang="\(language)"\(vertical ? " class=\"vrtl\"" : "")>
        <head>
        <meta charset="UTF-8"/>
        <title>\(XML.text(title))</title>
        <link rel="stylesheet" type="text/css" href="\(cssHref)"/>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }
}

public enum XML {
    public static func text(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
    public static func attr(_ s: String) -> String {
        text(s).replacingOccurrences(of: "\"", with: "&quot;")
    }
}
