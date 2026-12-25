import Foundation

/// 一份 XHTML（或 NCX、OPF）切成「標籤」和「文字」。只換文字，標籤原封不動寫回去。
struct MarkupText {
    enum Kind: Equatable { case open, close, empty }

    enum Token: Equatable {
        /// 原始寫法（&amp; 還沒換成 &）
        case text(String)
        case tag(name: String, kind: Kind, raw: String)
        /// 註解、CDATA、<?xml …?>、<!DOCTYPE …>，以及整個跳過的 <script>、<style>、<svg>、<math>
        case other(String)

        var raw: String {
            switch self {
            case .text(let s), .other(let s), .tag(_, _, let s): return s
            }
        }
    }

    var tokens: [Token]

    init(_ source: String) { tokens = Self.scan(source) }

    var string: String { tokens.reduce(into: "") { $0 += $1.raw } }

    // MARK: - 切開

    /// 裡面的東西整個不動
    private static let opaque: Set<String> = ["script", "style", "svg", "math"]

    private static func scan(_ source: String) -> [Token] {
        let s = Array(source.unicodeScalars)
        var out: [Token] = [], i = 0, textStart = 0
        func piece(_ a: Int, _ b: Int) -> String {
            var v = String.UnicodeScalarView()
            v.append(contentsOf: s[a ..< b])
            return String(v)
        }
        func find(_ word: String, from: Int) -> Int? {
            let w = Array(word.unicodeScalars)
            guard s.count >= w.count, from <= s.count - w.count else { return nil }
            var k = from
            while k <= s.count - w.count {
                if s[k] == w[0], s[k ..< k + w.count].elementsEqual(w) { return k + w.count }
                k += 1
            }
            return nil
        }
        func starts(_ word: String, _ at: Int) -> Bool {
            let w = Array(word.unicodeScalars)
            return at + w.count <= s.count && s[at ..< at + w.count].elementsEqual(w)
        }
        while i < s.count {
            guard s[i] == "<", i + 1 < s.count else { i += 1; continue }
            let next = s[i + 1]
            var end: Int?
            var token: ((String) -> Token)?
            if starts("<!--", i) {
                end = find("-->", from: i + 4) ?? s.count
                token = { .other($0) }
            } else if starts("<![CDATA[", i) {
                end = find("]]>", from: i + 9) ?? s.count
                token = { .other($0) }
            } else if next == "?" {
                end = find("?>", from: i + 2) ?? s.count
                token = { .other($0) }
            } else if next == "!" {
                // DOCTYPE 裡面可能有 [ … ]
                var k = i + 2, depth = 0
                while k < s.count, !(s[k] == ">" && depth <= 0) {
                    if s[k] == "[" { depth += 1 } else if s[k] == "]" { depth -= 1 }
                    k += 1
                }
                end = min(k + 1, s.count)
                token = { .other($0) }
            } else if next == "/" || next.properties.isAlphabetic || next == "_" {
                var k = i + 1, quote: Unicode.Scalar?
                while k < s.count {
                    if let q = quote { if s[k] == q { quote = nil } } else if s[k] == "\"" || s[k] == "'" { quote = s[k] } else if s[k] == ">" { break }
                    k += 1
                }
                guard k < s.count else { i += 1; continue }
                var n = next == "/" ? i + 2 : i + 1
                let nameStart = n
                while n < k, !s[n].properties.isWhitespace, s[n] != "/" { n += 1 }
                let name = piece(nameStart, n).lowercased()
                let kind: Kind = next == "/" ? .close : s[k - 1] == "/" ? .empty : .open
                if kind == .open, opaque.contains(name.split(separator: ":").last.map(String.init) ?? name) {
                    end = closing(name, s, from: k + 1) ?? s.count
                    token = { .other($0) }
                } else {
                    end = k + 1
                    token = { .tag(name: name, kind: kind, raw: $0) }
                }
            }
            guard let end, let token else { i += 1; continue }
            if textStart < i { out.append(.text(piece(textStart, i))) }
            out.append(token(piece(i, end)))
            i = end
            textStart = end
        }
        if textStart < s.count { out.append(.text(piece(textStart, s.count))) }
        return out
    }

    /// 同名標籤的結尾之後（<svg> 裡面還可能有 <svg>）
    private static func closing(_ name: String, _ s: [Unicode.Scalar], from: Int) -> Int? {
        let n = Array(name.unicodeScalars)
        func same(_ at: Int) -> Bool {
            guard at + n.count < s.count else { return false }
            for k in n.indices where s[at + k].properties.lowercaseMapping != String(n[k]) { return false }
            let after = s[at + n.count]
            return after == ">" || after == "/" || after.properties.isWhitespace
        }
        var depth = 1, i = from
        while i < s.count {
            if s[i] == "<", i + 1 < s.count {
                if s[i + 1] == "/", same(i + 2) {
                    depth -= 1
                    var k = i + 2
                    while k < s.count, s[k] != ">" { k += 1 }
                    if depth == 0 { return min(k + 1, s.count) }
                    i = k
                } else if same(i + 1), name != "script", name != "style" {
                    var k = i + 1
                    while k < s.count, s[k] != ">" { k += 1 }
                    if s[k - 1] != "/" { depth += 1 }
                    i = k
                }
            }
            i += 1
        }
        return nil
    }

    // MARK: - 一段一段

    /// 在一段文字中間、不會換段的標籤。<br> 算換段：很多書整章只有一個 <p>，每一行用 <br> 隔開。
    private static let inline: Set<String> = [
        "a", "abbr", "acronym", "b", "bdi", "bdo", "big", "cite", "code", "data", "del", "dfn", "em", "font", "i", "img", "ins", "kbd", "mark", "q",
        "rb", "rp", "rt", "rtc", "ruby", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var", "wbr",
    ]

    /// 沒有內容、XHTML 裡常寫成 <br> 的標籤
    private static let void: Set<String> = ["br", "img", "wbr"]

    /// 一段文字：tokens 的範圍，頭尾不含空白與包住整段的標籤
    struct Unit: Equatable { var range: Range<Int> }

    /// 有字的每一段
    func units() -> [Unit] {
        var out: [Unit] = [], start = 0
        func flush(_ end: Int) {
            guard start < end else { return }
            for r in split(start ..< end) { if let u = trimmed(r) { out.append(Unit(range: u)) } }
        }
        for (i, t) in tokens.enumerated() {
            var boundary = false
            switch t {
            case .text: break
            case .tag(let name, _, _): boundary = !Self.inline.contains(name)
            case .other(let raw): boundary = raw.hasPrefix("<?") || raw.hasPrefix("<!DOC") || raw.hasPrefix("<!doc")
            }
            if boundary { flush(i); start = i + 1 }
        }
        flush(tokens.count)
        return out
    }

    private func isOpen(_ i: Int) -> String? {
        if case .tag(let n, .open, _) = tokens[i], !Self.void.contains(n) { return n }
        return nil
    }

    private func isClose(_ i: Int) -> String? {
        if case .tag(let n, .close, _) = tokens[i], !Self.void.contains(n) { return n }
        return nil
    }

    private func hasLetters(_ r: Range<Int>) -> Bool {
        r.contains { if case .text(let s) = tokens[$0] { return Self.decode(s).contains { $0.isLetter } } else { return false } }
    }

    /// 開頭在這裡、結尾卻在別段的標籤：從那裡斷開
    private func split(_ r: Range<Int>) -> [Range<Int>] {
        var stack: [(Int, String)] = [], lonely: [Int] = []
        for i in r {
            if let n = isOpen(i) { stack.append((i, n)) } else if let n = isClose(i) {
                if stack.last?.1 == n { stack.removeLast() } else { lonely.append(i) }
            }
        }
        lonely = (lonely + stack.map(\.0)).sorted()
        var out: [Range<Int>] = [], a = r.lowerBound
        for i in lonely { out.append(a ..< i); a = i + 1 }
        out.append(a ..< r.upperBound)
        return out
    }

    private func trimmed(_ r: Range<Int>) -> Range<Int>? {
        guard hasLetters(r) else { return nil }
        var a = r.lowerBound, b = r.upperBound
        func partner(_ i: Int) -> Int? {
            var depth = 0
            for k in i ..< b {
                if isOpen(k) != nil { depth += 1 } else if isClose(k) != nil { depth -= 1 }
                if depth == 0 { return k }
            }
            return nil
        }
        func skippable(_ i: Int) -> Bool {
            switch tokens[i] {
            case .text(let s): return s.allSatisfy(\.isWhitespace)
            case .other: return true
            case .tag(let n, let kind, _): return kind == .empty || Self.void.contains(n)
            }
        }
        while a < b {
            if skippable(a) { a += 1; continue }
            if isOpen(a) != nil, let p = partner(a) {
                // 前面一整組沒有字（錨點、頁碼）
                if !hasLetters(a ..< p + 1), hasLetters(p + 1 ..< b), !visible(a ..< p + 1) { a = p + 1; continue }
                if p == b - 1 { a += 1; b -= 1; continue }
            }
            if b > a, skippable(b - 1) { b -= 1; continue }
            break
        }
        return a < b ? a ..< b : nil
    }

    private func visible(_ r: Range<Int>) -> Bool {
        r.contains { if case .text(let s) = tokens[$0] { return !s.allSatisfy(\.isWhitespace) } else { return false } }
    }

    // MARK: - 逐字換（字數不變）

    /// 把整段的字接起來交給 convert，再一個一個放回原來的標籤中間
    mutating func replaceCharacters(_ u: Unit, _ convert: ([Character]) -> [Character], phrases: (String) -> String = { $0 }) {
        var pieces: [(token: Int, items: [(raw: String, char: Character)])] = []
        for i in u.range { if case .text(let s) = tokens[i] { pieces.append((i, Self.items(s))) } }
        let old = pieces.flatMap { $0.items.map(\.char) }
        let new = convert(old)
        guard new.count == old.count else { return }
        var k = 0
        for p in pieces {
            var s = "", changed = false
            for item in p.items {
                if new[k] == item.char { s += item.raw } else { s += Self.escape(String(new[k])); changed = true }
                k += 1
            }
            let t = phrases(s)
            if changed || t != s { tokens[p.token] = .text(t) }
        }
    }

    /// 只有字，沒有標籤（校對時給 AI 看）
    func plain(_ u: Unit) -> [Character] {
        u.range.flatMap { i -> [Character] in if case .text(let s) = tokens[i] { return Self.items(s).map(\.char) } else { return [] } }
    }

    // MARK: - 給 AI 的寫法

    /// 標籤換成編號：<g1>…</g1> 是一對標籤，<x2/> 是單獨的東西（圖片、換行、註腳記號）
    struct Coded: Equatable {
        var text: String
        var groups: [Int: (open: String, close: String)] = [:]
        var singles: [Int: String] = [:]
        static func == (a: Coded, b: Coded) -> Bool { a.text == b.text }
        var isPlain: Bool { groups.isEmpty && singles.isEmpty }
    }

    func coded(_ u: Unit) -> Coded {
        var out = Coded(text: ""), next = 1
        var stack: [(number: Int, name: String)] = []
        var i = u.range.lowerBound
        while i < u.range.upperBound {
            defer { i += 1 }
            switch tokens[i] {
            case .text(let s):
                out.text += Self.decode(s).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: "")
            case .other(let raw):
                if raw.hasPrefix("<!--") { continue }
                out.singles[next] = raw
                out.text += "<x\(next)/>"
                next += 1
            case .tag(let name, let kind, let raw):
                if ["ruby", "rb"].contains(name) { continue }
                if kind == .open, ["rt", "rp", "rtc"].contains(name) {
                    // 注音：翻譯時拿掉
                    while i < u.range.upperBound, isClose(i) != name { i += 1 }
                    continue
                }
                if kind == .empty || Self.void.contains(name) {
                    if kind == .close || name == "wbr" { continue }
                    out.singles[next] = raw
                    out.text += "<x\(next)/>"
                    next += 1
                } else if kind == .open {
                    // 一整組沒有字母（註腳號碼）：當成一個東西
                    if let p = pair(i, in: u.range), !hasLetters(i ..< p + 1) {
                        out.singles[next] = tokens[i ... p].map(\.raw).joined()
                        out.text += "<x\(next)/>"
                        next += 1
                        i = p
                        continue
                    }
                    out.groups[next] = (raw, "")
                    out.text += "<g\(next)>"
                    stack.append((next, name))
                    next += 1
                } else if let top = stack.popLast() {
                    out.groups[top.number]?.close = raw
                    out.text += "</g\(top.number)>"
                }
            }
        }
        // 連著的空白只留一個（原始碼的換行與縮排）
        out.text = Self.collapse(out.text)
        return out
    }

    private func pair(_ i: Int, in r: Range<Int>) -> Int? {
        var depth = 0
        for k in i ..< r.upperBound {
            if isOpen(k) != nil { depth += 1 } else if isClose(k) != nil { depth -= 1 }
            if depth == 0 { return k }
        }
        return nil
    }

    /// 把 AI 的譯文換回標籤。strict：編號一定要一個不差，不然回傳 nil；不 strict：修到能用為止。
    static func decoded(_ answer: String, _ code: Coded, strict: Bool) -> String? {
        var out = "", stack: [Int] = [], used = Set<Int>(), usedSingles = Set<Int>()
        var rest = Substring(answer.replacingOccurrences(of: "\n", with: " "))
        while let at = rest.firstIndex(of: "<") {
            out += escape(String(rest[..<at]))
            rest = rest[at...]
            guard let end = rest.firstIndex(of: ">"), let mark = mark(rest[rest.index(after: at) ..< end]) else {
                // 書裡本來就有的 <
                out += "&lt;"
                rest = rest.dropFirst()
                continue
            }
            rest = rest[rest.index(after: end)...]
            switch mark {
            case .single(let n):
                guard let raw = code.singles[n], !usedSingles.contains(n) else { if strict { return nil }; continue }
                usedSingles.insert(n)
                out += raw
            case .open(let n):
                guard let g = code.groups[n], !used.contains(n) else { if strict { return nil }; continue }
                used.insert(n)
                stack.append(n)
                out += g.open
            case .close(let n):
                if stack.last == n {
                    stack.removeLast()
                    out += code.groups[n]!.close
                } else if strict {
                    return nil
                } else if let k = stack.lastIndex(of: n) {
                    while stack.count > k { out += code.groups[stack.removeLast()]!.close }
                }
            }
        }
        out += escape(String(rest))
        if strict {
            guard stack.isEmpty, used.count == code.groups.count, usedSingles.count == code.singles.count else { return nil }
        } else {
            while let n = stack.popLast() { out += code.groups[n]!.close }
            // 漏掉的圖片、註腳補在最後；漏掉的錨點也要留著，別的地方才連得過來
            for n in code.singles.keys.sorted() where !usedSingles.contains(n) { out += code.singles[n]! }
            for n in code.groups.keys.sorted() where !used.contains(n) && code.groups[n]!.open.contains("id=") { out += code.groups[n]!.open + code.groups[n]!.close }
        }
        return out
    }

    private enum Mark { case single(Int), open(Int), close(Int) }

    private static func mark(_ s: Substring) -> Mark? {
        var t = s.filter { !$0.isWhitespace }
        if t.hasPrefix("/g"), let n = Int(t.dropFirst(2)) { return .close(n) }
        if t.hasPrefix("x") {
            if t.hasSuffix("/") { t.removeLast() }
            return Int(t.dropFirst()).map { .single($0) }
        }
        if t.hasPrefix("g"), let n = Int(t.dropFirst()) { return .open(n) }
        return nil
    }

    mutating func replace(_ u: Unit, markup: String) {
        tokens[u.range.lowerBound] = .text(markup)
        for i in u.range.dropFirst() { tokens[i] = .text("") }
    }

    // MARK: - 字元與 &amp; 的寫法

    static func items(_ raw: String) -> [(raw: String, char: Character)] {
        var out: [(raw: String, char: Character)] = []
        out.reserveCapacity(raw.count)
        var rest = Substring(raw)
        while let c = rest.first {
            if c == "&", let end = rest.prefix(12).firstIndex(of: ";"), let ch = entity(rest[rest.index(after: rest.startIndex) ..< end]) {
                out.append((String(rest[...end]), ch))
                rest = rest[rest.index(after: end)...]
            } else {
                out.append((String(c), c))
                rest = rest.dropFirst()
            }
        }
        return out
    }

    static func decode(_ raw: String) -> String { raw.contains("&") ? String(items(raw).map(\.char)) : raw }

    private static let names: [String: Character] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
        "mdash": "—", "ndash": "–", "hellip": "…", "middot": "·", "bull": "•", "copy": "©", "emsp": "\u{2003}", "ensp": "\u{2002}", "thinsp": "\u{2009}",
        "laquo": "«", "raquo": "»", "times": "×", "deg": "°", "eacute": "é", "egrave": "è", "agrave": "à", "ccedil": "ç", "uuml": "ü", "ouml": "ö", "auml": "ä",
    ]

    private static func entity(_ s: Substring) -> Character? {
        if s.hasPrefix("#") {
            let n = s.dropFirst()
            let v = n.first == "x" || n.first == "X" ? UInt32(n.dropFirst(), radix: 16) : UInt32(n)
            return v.flatMap(Unicode.Scalar.init).map(Character.init)
        }
        return names[String(s)]
    }

    static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "&" || $0 == "<" || $0 == ">" || $0 == "\u{A0}" }) else { return s }
        return s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\u{A0}", with: "&#160;")
    }

    private static func collapse(_ s: String) -> String {
        var out = "", space = false
        for c in s {
            // 全形空白（U+3000）是排版的一部分，不併
            let blank = c == " " || c == "\t" || c == "\n"
            if !(blank && space) { out.append(blank ? " " : c) }
            space = blank
        }
        return out
    }

    // MARK: - 屬性

    static func attribute(_ name: String, in tag: String) -> String? {
        range(name, in: tag).map { decode(String(tag[$0])) }
    }

    /// 換掉一個屬性的值；本來沒有這個屬性就不動
    static func setting(_ name: String, to value: String, in tag: String) -> String {
        guard let r = range(name, in: tag) else { return tag }
        return tag.replacingCharacters(in: r, with: escape(value).replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;"))
    }

    private static func range(_ name: String, in tag: String) -> Range<String.Index>? {
        var i = tag.startIndex
        // 跳過標籤名稱
        while i < tag.endIndex, !tag[i].isWhitespace { i = tag.index(after: i) }
        while i < tag.endIndex {
            while i < tag.endIndex, tag[i].isWhitespace || tag[i] == "/" { i = tag.index(after: i) }
            let a = i
            while i < tag.endIndex, tag[i] != "=", tag[i] != ">", !tag[i].isWhitespace { i = tag.index(after: i) }
            let key = tag[a ..< i]
            while i < tag.endIndex, tag[i].isWhitespace { i = tag.index(after: i) }
            guard i < tag.endIndex, tag[i] == "=" else {
                if i < tag.endIndex, tag[i] == ">" { return nil }
                if key.isEmpty { return nil }
                continue
            }
            i = tag.index(after: i)
            while i < tag.endIndex, tag[i].isWhitespace { i = tag.index(after: i) }
            guard i < tag.endIndex, tag[i] == "\"" || tag[i] == "'" else { return nil }
            let q = tag[i]
            let b = tag.index(after: i)
            guard let e = tag[b...].firstIndex(of: q) else { return nil }
            if key == name { return b ..< e }
            i = tag.index(after: e)
        }
        return nil
    }
}
