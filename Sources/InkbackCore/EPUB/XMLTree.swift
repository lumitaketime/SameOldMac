import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// 很小的 XML 樹，給 container.xml、OPF、nav、NCX 用。
/// 元素名稱去掉命名空間前綴（`opf:item` → `item`）；屬性保留原本的寫法，用 `attr(_:)` 找時不分前綴。
public final class XMLTree {
    public let name: String
    public let qualifiedName: String
    public let attributes: [String: String]
    public private(set) var children: [XMLTree] = []
    /// 直接屬於這個元素的文字（不含後代）
    public fileprivate(set) var text: String = ""
    /// 文字與子元素照原本的順序
    private var ordered: [Piece] = []
    private enum Piece { case text(String), element(XMLTree) }
    public fileprivate(set) weak var parent: XMLTree?

    init(qualifiedName: String, attributes: [String: String]) {
        self.qualifiedName = qualifiedName
        if let colon = qualifiedName.lastIndex(of: ":") {
            self.name = String(qualifiedName[qualifiedName.index(after: colon)...])
        } else {
            self.name = qualifiedName
        }
        self.attributes = attributes
    }

    /// 找屬性：先找完全相同的名稱，再找「任何前綴:名稱」。
    public func attr(_ local: String) -> String? {
        if let v = attributes[local] { return v }
        for (k, v) in attributes where k.hasSuffix(":" + local) { return v }
        return nil
    }

    public func child(_ name: String) -> XMLTree? { children.first { $0.name == name } }
    public func children(_ name: String) -> [XMLTree] { children.filter { $0.name == name } }

    /// 深度優先找所有後代
    public func descendants(_ name: String) -> [XMLTree] {
        var out: [XMLTree] = []
        func walk(_ n: XMLTree) {
            for c in n.children {
                if c.name == name { out.append(c) }
                walk(c)
            }
        }
        walk(self)
        return out
    }

    public func firstDescendant(_ name: String) -> XMLTree? {
        for c in children {
            if c.name == name { return c }
            if let d = c.firstDescendant(name) { return d }
        }
        return nil
    }

    /// 這個元素裡所有文字（含後代），空白合併成一個空格
    public var allText: String {
        var parts: [String] = []
        func walk(_ n: XMLTree) {
            for piece in n.ordered {
                switch piece {
                case .text(let t): parts.append(t)
                case .element(let e): walk(e)
                }
            }
        }
        walk(self)
        return parts.joined().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    fileprivate func append(_ c: XMLTree) {
        c.parent = self
        children.append(c)
        ordered.append(.element(c))
    }

    fileprivate func appendText(_ t: String) {
        text += t
        if case .text(let last)? = ordered.last {
            ordered[ordered.count - 1] = .text(last + t)
        } else {
            ordered.append(.text(t))
        }
    }

    public static func parse(_ data: Data) throws -> XMLTree {
        if let tree = try? parseStrict(data) { return tree }
        // XHTML 常用 &nbsp; 這類 XML 沒定義的實體；換成數字寫法再試一次
        guard var s = String(data: data, encoding: .utf8) else { return try parseStrict(data) }
        for (name, code) in htmlEntities {
            s = s.replacingOccurrences(of: "&\(name);", with: "&#\(code);")
        }
        return try parseStrict(Data(s.utf8))
    }

    private static func parseStrict(_ data: Data) throws -> XMLTree {
        let parser = XMLParser(data: data)
        let builder = Builder()
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = builder.root else {
            throw EPUBError.badXML(parser.parserError?.localizedDescription ?? "無法解析")
        }
        return root
    }

    private static let htmlEntities: [(String, Int)] = [
        ("nbsp", 160), ("ensp", 8194), ("emsp", 8195), ("thinsp", 8201), ("mdash", 8212), ("ndash", 8211),
        ("hellip", 8230), ("lsquo", 8216), ("rsquo", 8217), ("ldquo", 8220), ("rdquo", 8221),
        ("middot", 183), ("copy", 169), ("reg", 174), ("trade", 8482), ("laquo", 171), ("raquo", 187),
        ("times", 215), ("bull", 8226), ("shy", 173), ("zwj", 8205), ("zwnj", 8204),
    ]

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLTree?
        var stack: [XMLTree] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let node = XMLTree(qualifiedName: elementName, attributes: attributeDict)
            if let top = stack.last { top.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.appendText(string)
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let s = String(data: CDATABlock, encoding: .utf8) { stack.last?.appendText(s) }
        }
    }
}
