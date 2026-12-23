import Foundation

/// 重建好的書（structure/book.json）
public struct BookStructure: Codable, Equatable, Sendable {
    public enum Block: Codable, Equatable, Sendable {
        case heading(level: Int, text: String, page: Int)
        case paragraph(text: String, page: Int)
        case picture(page: Int, rect: [Double])

        public var page: Int {
            switch self {
            case .heading(_, _, let p), .paragraph(_, let p), .picture(let p, _): return p
            }
        }
    }
    public struct Chapter: Codable, Equatable, Sendable {
        public var title: String
        public var blocks: [Block]
        public init(title: String, blocks: [Block]) { self.title = title; self.blocks = blocks }
    }
    public var vertical: Bool
    public var chapters: [Chapter]
    public init(vertical: Bool, chapters: [Chapter]) { self.vertical = vertical; self.chapters = chapters }

    public var characterCount: Int {
        chapters.reduce(0) { $0 + $1.blocks.reduce(0) { n, b in
            switch b {
            case .heading(_, let t, _), .paragraph(let t, _): return n + t.count
            case .picture: return n
            }
        } }
    }
}

/// M7：把一行一行的辨識結果接成段落、切成章
public struct StructureBuilder {
    let title: String

    public init(title: String) { self.title = title }

    /// 換算成「沿著行的方向」和「行往下排的方向」的座標，橫排直排用同一套規則
    private struct Row {
        var line: ScanLine
        var text: String
        var start: Double      // 行首（橫排是左邊，直排是上緣），以字為單位
        var end: Double
        var across: Double     // 行的位置（橫排是上緣，直排是離右邊的距離），以字為單位
        var size: Double       // 字的大小，相對於內文（1 是一樣大）
        var page: Int
        var count: Int { text.count }
    }

    public func build(_ pages: [ScanPage]) -> BookStructure {
        let textPages = pages.filter { $0.kind == .text && !$0.lines.isEmpty }
        let verticalVotes = textPages.reduce(0) { $0 + ($1.orientation == .vertical ? $1.lines.count : -$1.lines.count) }
        let vertical = verticalVotes > 0
        let body = median(textPages.map(\.charSize)) ?? 24
        let furniture = runningHeads(textPages)

        var blocks: [BookStructure.Block] = []
        var open: (text: String, page: Int)?      // 還沒結束的段落
        var openEnded = false                     // 上一行排滿了，下一行可能是同一段

        func close() {
            if let p = open, !p.text.isEmpty { blocks.append(.paragraph(text: p.text, page: p.page)) }
            open = nil
            openEnded = false
        }

        for page in pages {
            var pictures = page.pictures
            if page.kind == .picture {
                // 整頁是圖：不打斷跨頁的段落
                blocks.append(.picture(page: page.page, rect: pictures.count == 1 ? pictures[0] : [0, 0, 1, 1]))
                pictures = []
            }
            let unit = page.charSize > 0 ? page.charSize : body
            let rows = page.lines.compactMap { line -> Row? in
                guard !furniture.contains(key(line)) else { return nil }
                return row(line, page: page, unit: unit, bodyUnit: body)
            }
            guard !rows.isEmpty else {
                for r in pictures { blocks.append(.picture(page: page.page, rect: r)) }
                continue
            }
            // 內文的左右邊界：只看和內文同方向、大小相近的行
            let main = rows.filter { $0.line.orientation == page.orientation && $0.size > 0.7 && $0.size < 1.25 }
            let left = margin((main.isEmpty ? rows : main).map(\.start))
            let right = (main.isEmpty ? rows : main).map(\.end).max() ?? 0
            let isContents = looksLikeContents(rows)

            for (i, r) in rows.enumerated() {
                // 圖片插在它下面第一行之前
                while let pic = pictures.first, picturePosition(pic, page: page, unit: unit) < r.across {
                    if !openEnded { close() }
                    blocks.append(.picture(page: page.page, rect: pic))
                    pictures.removeFirst()
                }
                let indent = r.start - left
                let short = r.end < right - 2.5
                if let level = headingLevel(r, indent: indent, short: short, rows: rows, index: i, contents: isContents) {
                    close()
                    // 標題排成兩行：接在一起
                    if case .heading(let l, let t, let p)? = blocks.last, p == r.page, l == level || isNumberedHeading(t), i > 0,
                       abs(rows[i - 1].size - r.size) < 0.15, r.across - rows[i - 1].across < 2.2 * r.size,
                       !isNumberedHeading(r.text), t.count + r.count < 40 {
                        blocks[blocks.count - 1] = .heading(level: l, text: TextCleaner.join(t, isNumberedHeading(t) ? "　" + r.text : r.text), page: p)
                    } else {
                        blocks.append(.heading(level: level, text: spacedHeading(r.text), page: r.page))
                    }
                    continue
                }
                let sameKind = r.line.orientation == page.orientation
                let startsNew = indent > 1.2 || !openEnded || isContents || !sameKind
                if startsNew {
                    close()
                    open = (r.text, r.page)
                } else if let p = open {
                    open = (TextCleaner.join(p.text, r.text), p.page)
                } else {
                    open = (r.text, r.page)
                }
                // 行尾離右邊界還很遠，而且是句子結尾 → 段落結束
                let ended = "。！？」』）：…".contains(r.text.last ?? " ")
                openEnded = !(short && (ended || r.end < right - 6))
            }
            for r in pictures {
                if !openEnded { close() }
                blocks.append(.picture(page: page.page, rect: r))
            }
        }
        close()
        return BookStructure(vertical: vertical, chapters: split(blocks))
    }

    // MARK: - 行

    private func row(_ line: ScanLine, page: ScanPage, unit: Double, bodyUnit: Double) -> Row? {
        let text = TextCleaner.clean(line.text)
        guard !text.isEmpty, line.bbox.count == 4 else { return nil }
        // 只有一兩個點的一行是污點
        if text.count <= 2, text.allSatisfy({ ".·．・,，、。'`-_:：;".contains($0) }) { return nil }
        let W = Double(page.width) / unit, H = Double(page.height) / unit
        let x = line.bbox[0] * W, y = line.bbox[1] * H, w = line.bbox[2] * W, h = line.bbox[3] * H
        if line.orientation == .vertical {
            return Row(line: line, text: text, start: y, end: y + h, across: W - x - w, size: w, page: page.page)
        }
        return Row(line: line, text: text, start: x, end: x + w, across: y, size: h, page: page.page)
    }

    private func picturePosition(_ r: [Double], page: ScanPage, unit: Double) -> Double {
        guard r.count == 4 else { return 0 }
        if page.orientation == .vertical { return (1 - r[0] - r[2] / 2) * Double(page.width) / unit }
        return (r[1] + r[3] / 2) * Double(page.height) / unit
    }

    /// 最多行對齊的行首位置
    private func margin(_ starts: [Double]) -> Double {
        guard let lowest = starts.min() else { return 0 }
        var best = lowest, count = 0
        for s in starts {
            let n = starts.filter { abs($0 - s) < 0.7 }.count
            if n > count || (n == count && s < best) { best = s; count = n }
        }
        // 大部分的行都是段首（例如對話）：以最靠邊、至少兩行對齊的位置為準
        let near = starts.filter { $0 < best - 1.2 }
        for s in near.sorted() where starts.filter({ abs($0 - s) < 0.7 }).count >= 2 { return s }
        return best
    }

    // MARK: - 書眉與頁碼

    private func key(_ l: ScanLine) -> String { "\(l.page)-\(l.block)-\(l.line)" }

    /// 每頁邊緣重複出現的書眉，和頁碼
    private func runningHeads(_ pages: [ScanPage]) -> Set<String> {
        var out = Set<String>()
        var seen: [String: Set<Int>] = [:]
        var candidates: [(String, String, Int)] = []
        for p in pages {
            for l in p.lines where l.bbox.count == 4 {
                let t = TextCleaner.clean(l.text)
                let cx = l.bbox[0] + l.bbox[2] / 2, cy = l.bbox[1] + l.bbox[3] / 2
                let edge = cy < 0.12 || cy > 0.9 || (p.orientation == .vertical && (cx < 0.1 || cx > 0.9) && l.bbox[3] < 0.5)
                guard edge else { continue }
                if TextCleaner.isPageNumber(t) { out.insert(key(l)); continue }
                if isLoneSmallHead(l, text: t, page: p) { out.insert(key(l)); continue }
                // 書眉的字不會比內文大：大的是章標題，每章開頭都在同一個位置
                let size = l.orientation == .vertical ? l.bbox[2] * Double(p.width) : l.bbox[3] * Double(p.height)
                guard t.count <= 30, size < 1.15 * p.charSize else { continue }
                let base = normalized(t)
                guard !base.isEmpty else { continue }
                seen[base, default: []].insert(p.page)
                candidates.append((key(l), base, p.page))
            }
        }
        let need = max(2, min(4, pages.count / 8))
        for (k, base, page) in candidates {
            var hits = seen[base] ?? []
            if hits.count < need {
                // 辨識偶爾錯一兩個字：差一點點的也算同一句
                for (other, set) in seen where other != base && similar(base, other) { hits.formUnion(set) }
            }
            if hits.count >= need || hits.contains(where: { $0 != page && abs($0 - page) == 2 }) { out.insert(k) }
        }
        return out
    }

    /// 只出現一次的書眉（例如很短的章）：在最上緣、字比內文小、和內文隔得開
    private func isLoneSmallHead(_ l: ScanLine, text: String, page: ScanPage) -> Bool {
        guard l.orientation == .horizontal, text.count <= 20, l.bbox[1] < 0.08, page.charSize > 0 else { return false }
        let unit = page.charSize / Double(page.height)
        guard l.bbox[3] < 0.86 * unit else { return false }
        let bottom = l.bbox[1] + l.bbox[3]
        return page.lines.allSatisfy { $0 == l || $0.bbox[1] > bottom + 1.2 * unit || $0.bbox[1] + $0.bbox[3] <= bottom + 0.2 * unit }
    }

    /// 去掉數字和標點，只比文字
    private func normalized(_ s: String) -> String {
        String(s.filter { !$0.isNumber && !"〇○零 　·．.-—～|｜/／,，、".contains($0) && !$0.isWhitespace })
    }

    private func similar(_ a: String, _ b: String) -> Bool {
        guard a.count >= 4, b.count >= 4, abs(a.count - b.count) <= 1 else { return false }
        return EditDistance.distance(Array(a), Array(b)) <= max(1, a.count / 5)
    }

    // MARK: - 標題

    private static let numbered = try! NSRegularExpression(
        pattern: #"^(第[〇零一二三四五六七八九十百廿0-9０-９]{1,5}[章回篇卷部編講課]|卷[〇一二三四五六七八九十上中下]{1,3}(?=$|[　 ]))"#)
    private static let minor = try! NSRegularExpression(
        pattern: #"^(第[〇零一二三四五六七八九十百0-9]{1,4}節|[一二三四五六七八九十]{1,3}(、|　|$)|[（(][一二三四五六七八九十]{1,3}[）)])"#)
    private static let named: Set<String> = ["序", "自序", "前言", "序言", "緒論", "引言", "導言", "導論", "楔子", "目錄", "目次", "後記", "跋", "附錄",
                                              "結語", "結論", "尾聲", "代序", "譯序", "譯者序", "編者的話", "凡例", "參考書目", "參考文獻", "年表", "索引"]

    private func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// 「第二章為政」→「第二章　為政」：辨識時中間的空白常會不見
    private func spacedHeading(_ s: String) -> String {
        guard let m = Self.numbered.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) else { return s }
        let rest = s[r.upperBound...].drop { $0 == " " || $0 == "　" }
        guard let first = rest.first, TextCleaner.isCJK(first) else { return s }
        return s[r] + "　" + rest
    }

    private func isNumberedHeading(_ s: String) -> Bool { matches(Self.numbered, s) }

    /// 1 是章、2 是小節；不是標題回傳 nil
    private func headingLevel(_ r: Row, indent: Double, short: Bool, rows: [Row], index: Int, contents: Bool) -> Int? {
        let t = r.text
        let bare = t.filter { $0 != "　" && $0 != " " }
        guard t.count <= 32, short || r.size > 1.35 else { return nil }
        if contents { return Self.named.contains(String(bare)) ? 1 : nil }
        guard let last = t.last, !"。，、；：」』！？…".contains(last) || (r.size > 1.3 && "！？」』".contains(last)) else { return nil }
        let before = index > 0 ? r.across - rows[index - 1].across : .infinity
        let after = index + 1 < rows.count ? rows[index + 1].across - r.across : .infinity
        let alone = before > 2.1 && after > 2.1       // 上下都空得比較開
        if isNumberedHeading(t), t.count <= 28, short { return 1 }
        if Self.named.contains(String(bare)), r.size > 1.1 || alone { return 1 }
        if r.size > 1.55, t.count <= 20 { return 1 }
        if r.size > 1.25, t.count <= 24, short { return 2 }
        if matches(Self.minor, t), t.count <= 20, alone || r.size > 1.12 { return 2 }
        return nil
    }

    /// 目錄頁：多數的行以頁碼結尾，或有一長串點
    private func looksLikeContents(_ rows: [Row]) -> Bool {
        guard rows.count >= 4 else { return false }
        let hits = rows.filter { r in
            r.text.contains("……") && r.text.last.map { $0.isNumber || "〇一二三四五六七八九十".contains($0) } == true
                || TextCleaner.replace(r.text, #"^.{2,}?[　 …．.·]*[0-9]{1,3}$"#, with: "").isEmpty
        }
        return hits.count * 2 >= rows.count
    }

    // MARK: - 切章

    private func split(_ blocks: [BookStructure.Block]) -> [BookStructure.Chapter] {
        var chapters: [BookStructure.Chapter] = []
        var current = BookStructure.Chapter(title: "", blocks: [])
        func flush() { if !current.blocks.isEmpty { chapters.append(current) } }
        for b in blocks {
            if case .heading(1, let t, _) = b {
                flush()
                current = BookStructure.Chapter(title: t, blocks: [b])
            } else {
                current.blocks.append(b)
            }
        }
        flush()
        // 只有標題、沒有內文的章併到下一章（例如「第一部」後面接「第一章」）是書本來的樣子，保留
        for i in chapters.indices where chapters[i].title.isEmpty {
            chapters[i].title = i == 0 ? (chapters.count == 1 ? title : "書前") : title
        }
        // 太長的章（例如完全找不到標題的書）每 20 頁切一段，閱讀器才不會一次排幾百頁
        return chapters.flatMap { c -> [BookStructure.Chapter] in
            guard let first = c.blocks.first?.page, let last = c.blocks.last?.page, last - first >= 40 else { return [c] }
            var parts: [BookStructure.Chapter] = []
            var bucket: [BookStructure.Block] = [], from = first
            for b in c.blocks {
                if b.page - from >= 20, !bucket.isEmpty {
                    parts.append(.init(title: parts.isEmpty ? c.title : "\(c.title)（第 \(from) 頁起）", blocks: bucket))
                    bucket = []
                    from = b.page
                }
                bucket.append(b)
            }
            if !bucket.isEmpty { parts.append(.init(title: parts.isEmpty ? c.title : "\(c.title)（第 \(from) 頁起）", blocks: bucket)) }
            return parts
        }
    }

    private func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        return v.sorted()[v.count / 2]
    }
}

/// 編輯距離：算錯字率、比對書眉用
public enum EditDistance {
    public static func distance<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0 ... b.count)
        for i in 1 ... a.count {
            var diag = row[0]
            row[0] = i
            for j in 1 ... b.count {
                let up = row[j]
                row[j] = min(up + 1, row[j - 1] + 1, diag + (a[i - 1] == b[j - 1] ? 0 : 1))
                diag = up
            }
        }
        return row[b.count]
    }

    /// 錯字率（CER）。只比文字與數字，不比空白；punctuation 決定要不要算標點。
    public static func characterErrorRate(truth: String, result: String, punctuation: Bool) -> Double {
        func strip(_ s: String) -> [Character] {
            s.filter { c in !c.isWhitespace && (punctuation || c.isLetter || c.isNumber) }.map { $0 }
        }
        let t = strip(truth), r = strip(TextCleaner.replace(result, #"［圖：第 \d+ 頁］"#, with: ""))
        return t.isEmpty ? (r.isEmpty ? 0 : 1) : Double(distance(t, r)) / Double(t.count)
    }
}
