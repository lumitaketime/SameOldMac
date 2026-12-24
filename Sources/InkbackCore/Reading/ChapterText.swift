import Foundation

/// 一章的純文字。位置和閱讀器網頁裡的算法一樣：把 `<body>` 裡所有文字節點接起來，以 UTF-16 計。
/// 搜尋、螢光筆、書籤都用這個位置，所以不必真的打開網頁就能算。
public struct ChapterText: Sendable {
    /// 全部文字，和網頁裡的一字不差（包括換行、注音）
    public let raw: [UInt16]
    /// 搜尋用的文字：不分大小寫與全形半形，略過注音，換行與多餘空白拿掉；段落之間隔一個 0
    let folded: [UInt16]
    /// folded 的每個字在 raw 的位置
    let origin: [Int32]

    public struct Match: Equatable, Sendable {
        public var start: Int
        public var end: Int
        var foldedStart: Int
        var foldedEnd: Int
    }

    public init(xhtml data: Data) {
        var scanner = Scanner(Self.decode(data))
        scanner.run()
        raw = scanner.text
        (folded, origin) = Self.fold(scanner.text, hidden: scanner.hidden, breaks: scanner.breaks)
    }

    /// 測試用：直接給文字
    init(plain: String) {
        raw = Array(plain.utf16)
        (folded, origin) = Self.fold(raw, hidden: [Bool](repeating: false, count: raw.count), breaks: [])
    }

    // MARK: - 取文字

    /// 第 start 到 end 個字（以 UTF-16 計），略過注音，換行與空白併起來
    /// lineBreaks：段落之間換行（拷貝用），不然空一格
    public func text(_ start: Int, _ end: Int, lineBreaks: Bool = false) -> String {
        guard start < end else { return "" }
        let a = lowerBound(start), b = lowerBound(end)
        return string(a, b, lineBreaks: lineBreaks)
    }

    /// 某個位置之後的一小段，給書籤當說明
    public func excerpt(from offset: Int, length: Int = 40) -> String {
        let a = lowerBound(offset)
        return string(a, min(folded.count, a + length))
    }

    /// 找到的地方和它的前後文
    public func context(_ m: Match, before: Int, after: Int) -> (before: String, match: String, after: String) {
        (string(max(0, m.foldedStart - before), m.foldedStart),
         string(m.foldedStart, m.foldedEnd),
         string(m.foldedEnd, min(folded.count, m.foldedEnd + after)))
    }

    private func lowerBound(_ offset: Int) -> Int {
        var lo = 0, hi = origin.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(origin[mid]) < offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// folded 的一段換回原來的字；段落之間空一格或換行
    private func string(_ from: Int, _ to: Int, lineBreaks: Bool = false) -> String {
        guard from < to else { return "" }
        var a = from, b = to
        if (0xDC00 ... 0xDFFF).contains(folded[a]) { a += 1 }
        if b > a, (0xD800 ... 0xDBFF).contains(folded[b - 1]) { b -= 1 }
        guard a < b else { return "" }
        let units = (a ..< b).map { i -> UInt16 in folded[i] == 0 ? (lineBreaks ? 0x0A : 0x20) : folded[i] == 0x20 ? 0x20 : raw[Int(origin[i])] }
        return String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 搜尋

    /// 要搜尋的字也照同樣的規則整理
    public static func foldedQuery(_ s: String) -> [UInt16] {
        let u = Array(s.trimmingCharacters(in: .whitespacesAndNewlines).utf16)
        return fold(u, hidden: [Bool](repeating: false, count: u.count), breaks: []).0
    }

    public func matches(_ query: [UInt16], limit: Int = .max) -> [Match] {
        guard let first = query.first, folded.count >= query.count, limit > 0 else { return [] }
        var out: [Match] = []
        folded.withUnsafeBufferPointer { text in
            query.withUnsafeBufferPointer { q in
                let last = text.count - q.count
                var i = 0
                while i <= last {
                    if text[i] == first {
                        var k = 1
                        while k < q.count, text[i + k] == q[k] { k += 1 }
                        if k == q.count {
                            out.append(Match(start: Int(origin[i]), end: Int(origin[i + k - 1]) + 1, foldedStart: i, foldedEnd: i + k))
                            if out.count >= limit { return }
                            i += k
                            continue
                        }
                    }
                    i += 1
                }
            }
        }
        return out
    }

    /// 中日韓文字與標點：前後的空白不算數
    private static func isWide(_ u: UInt16) -> Bool { u >= 0x2E80 || (0x2010 ... 0x2027).contains(u) }

    static func foldUnit(_ u: UInt16) -> UInt16 {
        var c = u
        if (0xFF01 ... 0xFF5E).contains(c) { c -= 0xFEE0 }
        if (0x41 ... 0x5A).contains(c) || ((0xC0 ... 0xDE).contains(c) && c != 0xD7) { c += 0x20 }
        return c
    }

    private static func fold(_ raw: [UInt16], hidden: [Bool], breaks: [Int]) -> ([UInt16], [Int32]) {
        var out: [UInt16] = [], origin: [Int32] = []
        out.reserveCapacity(raw.count)
        origin.reserveCapacity(raw.count)
        var nextBreak = 0, space = -1, broke = false
        /// 上一個字是不是寬的（看原來的字，全形英文也算）
        var wide = true
        for (i, u) in raw.enumerated() {
            while nextBreak < breaks.count, breaks[nextBreak] <= i { broke = true; nextBreak += 1 }
            if hidden[i] { continue }
            switch u {
            case 0x09, 0x0A, 0x0D, 0x20, 0xA0, 0x3000:
                if space < 0 { space = i }
                continue
            case 0xAD, 0x200B ... 0x200D, 0xFEFF:
                continue
            default:
                break
            }
            if broke {
                if !out.isEmpty { out.append(0); origin.append(Int32(i)) }
            } else if space >= 0, !out.isEmpty, !wide, !isWide(u) {
                out.append(0x20)
                origin.append(Int32(space))
            }
            (broke, space, wide) = (false, -1, isWide(u))
            out.append(foldUnit(u))
            origin.append(Int32(i))
        }
        return (out, origin)
    }

    // MARK: - 讀 XHTML

    private static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        return String(decoding: body, as: UTF8.self)
    }

    /// 只做一件事：照網頁的規則把 `<body>` 裡的文字節點接起來。遇到寫壞的標籤也不會停。
    private struct Scanner {
        let s: [UInt16]
        var i = 0
        var text: [UInt16] = []
        /// 注音、程式碼這類不該被搜尋到的字
        var hidden: [Bool] = []
        /// 段落的分界
        var breaks: [Int] = []
        private var hiddenDepth = 0

        static let blocks: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "dl", "dt", "dd", "blockquote",
            "figure", "figcaption", "section", "article", "aside", "header", "footer", "nav", "table", "tr", "td", "th", "caption", "pre",
            "hr", "br", "body", "svg", "text", "title"]
        static let hiddenTags: Set<String> = ["rt", "rp", "rtc", "script", "style"]

        init(_ string: String) {
            // XML 規定換行一律當成 \n
            s = Array(string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").utf16)
        }

        mutating func run() {
            i = bodyStart()
            while i < s.count {
                let c = s[i]
                if c == 0x3C {              // <
                    if starts("<!--") { skip(past: "-->") }
                    else if starts("<![CDATA[") { cdata() }
                    else if i + 1 < s.count, s[i + 1] == 0x21 || s[i + 1] == 0x3F { skip(past: ">") }
                    else if i + 1 < s.count, isNameStart(s[i + 1]) || s[i + 1] == 0x2F { if !tag() { return } }
                    else { add(c); i += 1 }
                } else if c == 0x26 {       // &
                    entity()
                } else {
                    add(c)
                    i += 1
                }
            }
        }

        private mutating func add(_ u: UInt16) {
            text.append(u)
            hidden.append(hiddenDepth > 0)
        }

        private func isNameStart(_ u: UInt16) -> Bool { (0x41 ... 0x5A).contains(u) || (0x61 ... 0x7A).contains(u) || u == 0x5F || u >= 0x80 }

        private func starts(_ p: String, at k: Int? = nil) -> Bool {
            var j = k ?? i
            for u in p.utf16 {
                guard j < s.count, s[j] == u else { return false }
                j += 1
            }
            return true
        }

        private mutating func skip(past p: String) {
            while i < s.count, !starts(p) { i += 1 }
            i = min(s.count, i + p.utf16.count)
        }

        private mutating func cdata() {
            i += 9
            while i < s.count, !starts("]]>") { add(s[i]); i += 1 }
            i = min(s.count, i + 3)
        }

        /// `<body …>` 後面第一個字；沒有 body 就從頭開始
        private func bodyStart() -> Int {
            var j = 0
            while j + 5 < s.count {
                if starts("<!--", at: j) {
                    j += 4
                    while j < s.count, !starts("-->", at: j) { j += 1 }
                } else if s[j] == 0x3C, starts("<body", at: j) || starts("<BODY", at: j) {
                    return tagEnd(j).next
                }
                j += 1
            }
            return 0
        }

        /// 標籤的結尾（引號裡的 > 不算）
        private func tagEnd(_ from: Int) -> (next: Int, selfClosing: Bool) {
            var j = from + 1, quote: UInt16 = 0
            while j < s.count {
                let c = s[j]
                if quote != 0 { if c == quote { quote = 0 } }
                else if c == 0x22 || c == 0x27 { quote = c }
                else if c == 0x3E { return (j + 1, s[j - 1] == 0x2F) }
                j += 1
            }
            return (s.count, false)
        }

        /// 處理一個標籤；到了 `</body>` 回傳 false
        private mutating func tag() -> Bool {
            let closing = s[i + 1] == 0x2F
            var j = i + (closing ? 2 : 1), name: [UInt16] = []
            while j < s.count, s[j] != 0x3E, s[j] != 0x2F, s[j] != 0x20, s[j] != 0x09, s[j] != 0x0A { name.append(s[j]); j += 1 }
            var n = String(decoding: name, as: UTF16.self).lowercased()
            if let colon = n.lastIndex(of: ":") { n = String(n[n.index(after: colon)...]) }
            let end = tagEnd(i)
            i = end.next
            if closing, n == "body" { return false }
            if Self.blocks.contains(n), breaks.last != text.count { breaks.append(text.count) }
            guard Self.hiddenTags.contains(n) else { return true }
            if closing { hiddenDepth = max(0, hiddenDepth - 1); return true }
            if end.selfClosing { return true }
            hiddenDepth += 1
            if n == "script" || n == "style" {
                // 裡面的 < 不是標籤
                while i < s.count, !(s[i] == 0x3C && i + 1 < s.count && s[i + 1] == 0x2F) { add(s[i]); i += 1 }
            }
            return true
        }

        private mutating func entity() {
            var j = i + 1, name: [UInt16] = []
            while j < s.count, s[j] != 0x3B, name.count < 12, s[j] != 0x26, s[j] != 0x3C, s[j] > 0x20 { name.append(s[j]); j += 1 }
            guard j < s.count, s[j] == 0x3B, let value = Self.value(String(decoding: name, as: UTF16.self)) else {
                add(0x26)
                i += 1
                return
            }
            for u in String(Character(value)).utf16 { add(u) }
            i = j + 1
        }

        private static func value(_ name: String) -> Unicode.Scalar? {
            if name.hasPrefix("#x") || name.hasPrefix("#X") { return UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init) }
            if name.hasPrefix("#") { return UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init) }
            return named[name].flatMap(Unicode.Scalar.init)
        }

        static let named: [String: UInt32] = Dictionary(uniqueKeysWithValues:
            [("amp", 38), ("lt", 60), ("gt", 62), ("quot", 34), ("apos", 39)] + XMLTree.htmlEntities.map { ($0.0, UInt32($0.1)) })
    }
}

/// 整本書的文字，用到哪一章才讀哪一章
public final class BookTexts: @unchecked Sendable {
    public let paths: [String]
    private let source: EPUBSource
    private var cache: [Int: ChapterText] = [:]
    private let lock = NSLock()

    public init(paths: [String], source: EPUBSource) {
        self.paths = paths
        self.source = source
    }

    /// 已經解開的書
    public convenience init(book: EPUBBook, root: URL) {
        self.init(paths: book.spine.map(\.path), source: DirectorySource(root: root))
    }

    /// 還沒解開的 EPUB 檔
    public convenience init(epub: URL) throws {
        let source = try BookFiles.openSource(epub)
        self.init(paths: try EPUBParser.parse(source).spine.map(\.path), source: source)
    }

    public func chapter(_ i: Int) -> ChapterText? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[i] { return c }
        guard paths.indices.contains(i), let data = try? source.data(at: paths[i]) else { return nil }
        let c = ChapterText(xhtml: data)
        cache[i] = c
        return c
    }

    /// 全書搜尋。結果照書的順序；超過 limit 筆就停。
    public func search(_ query: String, limit: Int = 1000, isCancelled: () -> Bool = { false }) -> SearchResult {
        let q = ChapterText.foldedQuery(query)
        var result = SearchResult(query: query)
        guard !q.isEmpty else { return result }
        for i in paths.indices {
            if isCancelled() { break }
            guard let c = chapter(i) else { continue }
            for m in c.matches(q, limit: limit - result.hits.count + 1) {
                if result.hits.count >= limit { result.truncated = true; return result }
                let around = c.context(m, before: 14, after: 46)
                result.hits.append(SearchHit(id: result.hits.count, spine: i, start: m.start, end: m.end,
                                             before: around.before, match: around.match, after: around.after))
            }
        }
        return result
    }
}

/// 搜尋到的一筆
public struct SearchHit: Identifiable, Equatable, Sendable {
    public let id: Int
    public let spine: Int
    public let start: Int
    public let end: Int
    public let before: String
    public let match: String
    public let after: String
}

public struct SearchResult: Equatable, Sendable {
    public var query: String
    public var hits: [SearchHit] = []
    /// 筆數太多，只列出前面的
    public var truncated = false
    public init(query: String) { self.query = query }
}
