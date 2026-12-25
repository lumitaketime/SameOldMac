import Foundation

/// 一本要換文字的 EPUB：把有字的檔案拆成一段一段，換好之後組成新的 EPUB。
/// 標籤、圖片、版面都原樣搬過去。
struct TranslatableBook {
    struct Document {
        var path: String
        var markup: MarkupText
        var units: [MarkupText.Unit]
    }

    let archive: ZipArchive
    let book: EPUBBook
    /// 閱讀順序的章節在前，目錄等其他檔案在後
    var documents: [Document]

    init(url: URL) throws { try self.init(archive: ZipArchive(url: url)) }

    init(archive: ZipArchive) throws {
        self.archive = archive
        book = try EPUBParser.parse(archive)
        var seen = Set<String>()
        let pages = book.spine.map(\.path) + book.manifest.filter { ["application/xhtml+xml", "text/html"].contains($0.mediaType) }.map(\.path)
        let ncx = book.manifest.filter { $0.mediaType == "application/x-dtbncx+xml" }.map(\.path)
        let kinds = Dictionary(book.manifest.map { ($0.path, $0.mediaType) }, uniquingKeysWith: { a, _ in a })
        let list = (pages + ncx).filter { p in
            seen.insert(p).inserted && archive.contains(p) && !(kinds[p]?.hasPrefix("image/") ?? false)
        }
        var docs = [Document?](repeating: nil, count: list.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            guard let d = try? archive.contents(of: list[i]) else { return }
            let m = MarkupText(Self.decode(d))
            let doc = Document(path: list[i], markup: m, units: m.units())
            lock.lock(); docs[i] = doc; lock.unlock()
        }
        documents = docs.compactMap { $0 }
    }

    /// EPUB 規定用 UTF-8 或 UTF-16
    static func decode(_ d: Data) -> String {
        if d.count >= 2, d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]), let s = String(data: d, encoding: .utf16) { return s }
        let s = String(decoding: d, as: UTF8.self)
        return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
    }

    /// 前面幾章的文字，用來判斷是哪一種語言
    var sample: String {
        var out = ""
        for d in documents {
            for u in d.units { out += String(d.markup.plain(u)) }
            if out.count > 20000 { break }
        }
        return out
    }

    // MARK: - 簡繁互換

    /// 回傳換完之後，每一段的文字要不要再改（AI 檢查的結果）：key 是換好的那一段，value 是改好的（字數一樣）
    mutating func convert(_ c: ChineseConverter, corrections: [String: String] = [:]) {
        var docs = documents
        let lock = NSLock()
        let source = documents
        DispatchQueue.concurrentPerform(iterations: source.count) { i in
            var d = source[i]
            for u in d.units {
                d.markup.replaceCharacters(u, { old in
                    let new = c.characters(old)
                    guard !corrections.isEmpty, let fixed = corrections[String(new)].map(Array.init), fixed.count == new.count else { return new }
                    return fixed
                }, phrases: c.phrases)
            }
            // 圖片說明
            for (k, t) in d.markup.tokens.enumerated() {
                guard case .tag(let name, let kind, var raw) = t, kind != .close else { continue }
                for a in ["alt", "title"] { if let v = MarkupText.attribute(a, in: raw), !v.isEmpty { raw = MarkupText.setting(a, to: c.text(v), in: raw) } }
                d.markup.tokens[k] = .tag(name: name, kind: kind, raw: raw)
            }
            lock.lock(); docs[i] = d; lock.unlock()
        }
        documents = docs
    }

    // MARK: - 組成新書

    struct Metadata {
        var title: String
        /// 作者的名字怎麼換
        var person: (String) -> String
        /// 其他文字欄位怎麼換
        var other: (String) -> String
        var target: TranslateTarget
        /// 「Claude Opus 5.6」：由 AI 翻譯的書註明譯者
        var translator: String?
        var identifier: String
        var modified = Date()
    }

    func epub(_ m: Metadata) throws -> Data {
        let oldLanguage = book.language?.split(separator: "-").first.map { $0.lowercased() } ?? ""
        // 直排的中文、日文書翻成英文、韓文：改成橫排
        let flatten = !m.target.isVerticalScript && (book.hasVerticalWriting || book.isRightToLeft)
        // 字型混淆的金鑰是由書的識別碼算出來的，這種書不能換識別碼
        let keepsID = archive.contains("META-INF/encryption.xml")
        let changed = Dictionary(documents.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let sheets = Set(book.manifest.filter { $0.mediaType == "text/css" }.map(\.path))

        var zip = ZipWriter(), added = Set<String>()
        zip.add(path: "mimetype", string: "application/epub+zip")
        added.insert("mimetype")
        for e in archive.entries where !e.isDirectory && added.insert(e.path).inserted {
            if e.path == book.opfPath {
                zip.add(path: e.path, string: opf(m, flatten: flatten, keepsID: keepsID))
            } else if let d = changed[e.path] {
                var t = d.markup
                Self.setLanguage(&t, from: oldLanguage, to: m.target.tag)
                if !keepsID, let old = book.identifier { Self.setNCXIdentifier(&t, from: old, to: m.identifier) }
                var s = Self.asUTF8(t.string)
                if flatten { s = Self.horizontal(s) }
                zip.add(path: e.path, string: s)
            } else if sheets.contains(e.path), let d = try? archive.contents(of: e) {
                // 內嵌字型常常只收了原文用到的字，新書改用系統字型，不然會一個字一種樣子
                var s = Self.decode(d).replacingOccurrences(of: #"@font-face\s*\{[^}]*\}"#, with: "", options: .regularExpression)
                if flatten { s = Self.horizontal(s) }
                zip.add(path: e.path, string: s)
            } else {
                zip.add(path: e.path, data: try archive.contents(of: e))
            }
        }
        return zip.finish()
    }

    private static func asUTF8(_ s: String) -> String {
        guard s.hasPrefix("<?xml"), let end = s.range(of: "?>") else { return s }
        let head = s[..<end.lowerBound].replacingOccurrences(of: #"encoding\s*=\s*("[^"]*"|'[^']*')"#, with: #"encoding="utf-8""#, options: .regularExpression)
        return head + s[end.lowerBound...]
    }

    private static func horizontal(_ s: String) -> String {
        s.replacingOccurrences(of: #"(writing-mode\s*:\s*)(vertical-rl|vertical-lr|tb-rl|tb)"#, with: "$1horizontal-tb", options: .regularExpression)
    }

    private static func setLanguage(_ m: inout MarkupText, from old: String, to tag: String) {
        for (i, t) in m.tokens.enumerated() {
            guard case .tag(let name, let kind, var raw) = t, kind != .close else { continue }
            let root = name == "html" || name == "ncx"
            var found = false
            for a in ["xml:lang", "lang"] {
                guard let v = MarkupText.attribute(a, in: raw) else { continue }
                found = true
                let main = v.split(separator: "-").first.map { $0.lowercased() } ?? ""
                if root || (!old.isEmpty && main == old) { raw = MarkupText.setting(a, to: tag, in: raw) }
            }
            // 沒寫語言的章節：補上，漢字才會用對字形
            if name == "html", !found, let at = raw.lastIndex(of: ">") { raw.insert(contentsOf: " lang=\"\(tag)\" xml:lang=\"\(tag)\"", at: at) }
            m.tokens[i] = .tag(name: name, kind: kind, raw: raw)
        }
    }

    private static func setNCXIdentifier(_ m: inout MarkupText, from old: String, to new: String) {
        for (i, t) in m.tokens.enumerated() {
            guard case .tag("meta", let kind, let raw) = t, MarkupText.attribute("name", in: raw) == "dtb:uid",
                  MarkupText.attribute("content", in: raw)?.trimmingCharacters(in: .whitespaces) == old else { continue }
            m.tokens[i] = .tag(name: "meta", kind: kind, raw: MarkupText.setting("content", to: new, in: raw))
        }
    }

    private func opf(_ m: Metadata, flatten: Bool, keepsID: Bool) -> String {
        var t = MarkupText(Self.decode((try? archive.contents(of: book.opfPath)) ?? Data()))
        let package = t.tokens.lazy.compactMap { k -> String? in if case .tag(let n, _, let raw) = k, n.hasSuffix("package") { return raw } else { return nil } }.first ?? ""
        let uid = MarkupText.attribute("unique-identifier", in: package)
        var titles = 0
        for i in t.tokens.indices {
            guard case .tag(let full, let kind, let raw) = t.tokens[i], kind != .close else { continue }
            let name = full.split(separator: ":").last.map(String.init) ?? full
            // 這個標籤後面緊接著的文字
            let hasText = kind == .open && i + 1 < t.tokens.count
            var text: String? {
                if hasText, case .text(let s) = t.tokens[i + 1] { return MarkupText.decode(s) } else { return nil }
            }
            func put(_ s: String) { t.tokens[i + 1] = .text(MarkupText.escape(s)) }
            switch name {
            case "title":
                guard let old = text else { continue }
                titles += 1
                put(titles == 1 ? m.title : m.other(old))
            case "creator", "contributor":
                if let old = text { put(m.person(old)) }
            case "publisher", "subject", "description":
                if let old = text { put(m.other(old)) }
            case "language":
                if text != nil { put(m.target.tag) }
            case "identifier":
                if text != nil, !keepsID, let uid, MarkupText.attribute("id", in: raw) == uid { put(m.identifier) }
            case "meta":
                if MarkupText.attribute("property", in: raw) == "dcterms:modified", text != nil {
                    let f = ISO8601DateFormatter()
                    f.formatOptions = [.withInternetDateTime]
                    put(f.string(from: m.modified))
                }
            case "spine":
                if flatten { t.tokens[i] = .tag(name: full, kind: kind, raw: MarkupText.setting("page-progression-direction", to: "ltr", in: raw)) }
            default: break
            }
        }
        if let who = m.translator, let end = t.tokens.lastIndex(where: { if case .tag(let n, .close, _) = $0 { return n.hasSuffix("metadata") } else { return false } }) {
            t.tokens.insert(.other("<dc:contributor xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\(MarkupText.escape(who))（AI 翻譯）</dc:contributor>"), at: end)
        }
        return Self.asUTF8(t.string)
    }
}
