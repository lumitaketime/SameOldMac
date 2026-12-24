import Foundation

/// 做好的書裡的一段文字
public struct BookPassage: Equatable, Sendable {
    public var before: String
    public var text: String
    public var after: String
    /// 這一段開始的原書頁碼（EPUB 裡段落的 data-page）；不知道是 nil
    public var page: Int?

    public init(before: String, text: String, after: String, page: Int?) {
        self.before = before; self.text = text; self.after = after; self.page = page
    }
}

/// 從做好的書找回原書的哪一頁、哪一行（閱讀時對照原書用）
public enum LineLocator {
    public struct Place: Equatable, Sendable {
        public var page: Int
        /// ScanLine 的 page-block-line；只知道頁碼時是 nil
        public var line: String?
        /// 在這一行的哪裡（0 是開頭，1 是結尾）
        public var along: Double = 0
    }

    public static func find(_ p: BookPassage, in project: MakeProject, pages range: ClosedRange<Int>) -> Place? {
        let patches = project.loadPatches()
        func load(_ r: ClosedRange<Int>) -> [ScanPage] {
            r.compactMap { project.loadPage($0) }.map { MakeProject.apply(patches, to: $0) }
        }
        if let page = p.page {
            // 段落可能跨好幾頁：先找開始的那一頁往後幾頁
            let a = min(max(page, range.lowerBound), range.upperBound), b = min(range.upperBound, a + 5)
            if let hit = find(p, pages: load(a ... b)) { return hit }
        }
        if let hit = find(p, pages: load(range)) { return hit }
        return p.page.map { Place(page: min(max($0, range.lowerBound), range.upperBound), line: nil) }
    }

    /// pages 是套用過修改的辨識結果
    public static func find(_ p: BookPassage, pages: [ScanPage]) -> Place? {
        var chars: [Character] = [], owner: [Int] = [], lines: [(page: Int, key: String)] = []
        for page in pages {
            for l in page.lines {
                lines.append((l.page, "\(l.page)-\(l.block)-\(l.line)"))
                for c in squeeze(TextCleaner.clean(l.text)) {
                    chars.append(c)
                    owner.append(lines.count - 1)
                }
            }
        }
        let text = squeeze(p.text), before = squeeze(p.before), after = squeeze(p.after)
        // 前後文越長越準；中間夾著頁碼、書眉時會對不上，就只看一邊，或縮短再試
        for (a, b) in [(12, 12), (0, 12), (12, 0), (6, 6), (0, 6), (6, 0), (3, 3), (0, 3), (3, 0), (1, 1), (0, 0)] {
            let head = before.suffix(a), tail = after.prefix(b)
            // 選了很長一段：前面幾個字就夠找到開頭
            let needle = head + text.prefix(24) + (text.count <= 24 ? tail : [])
            guard needle.count >= 2 || a + b == 0 && !needle.isEmpty else { continue }
            if let at = index(of: Array(needle), in: chars) {
                let i = owner[min(at + head.count, owner.count - 1)]
                let first = owner.firstIndex(of: i) ?? 0, last = owner.lastIndex(of: i) ?? first
                return Place(page: lines[i].page, line: lines[i].key,
                             along: Double(min(at + head.count, last) - first) / Double(max(last - first, 1)))
            }
        }
        return nil
    }

    private static func squeeze(_ s: String) -> [Character] { s.filter { !$0.isWhitespace && $0 != "\u{3000}" }.map { $0 } }

    private static func index(of needle: [Character], in text: [Character]) -> Int? {
        guard let first = needle.first, text.count >= needle.count else { return nil }
        for i in 0 ... text.count - needle.count where text[i] == first {
            if text[i ..< i + needle.count].elementsEqual(needle) { return i }
        }
        return nil
    }
}
