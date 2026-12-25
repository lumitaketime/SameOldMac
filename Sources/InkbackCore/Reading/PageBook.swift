import Foundation

/// 一頁一頁的書（PDF）：沒有章節，位置就是第幾頁（從 0 開始）
public enum PageBook {
    public struct OutlineItem: Equatable, Sendable {
        public var title: String
        public var level: Int
        /// 從 0 開始
        public var page: Int
        public init(title: String, level: Int, page: Int) {
            (self.title, self.level, self.page) = (title, level, page)
        }
    }

    /// 給閱讀器用的書目：整本算一章，目錄的錨點是頁碼
    public static func book(title: String, author: String, outline: [OutlineItem], rightToLeft: Bool) -> EPUBBook {
        let toc = outline.enumerated().map { i, o in
            TOCEntry(id: i, title: o.title, path: "", fragment: fragment(page: o.page), level: o.level, spineIndex: 0)
        }
        return EPUBBook(identifier: nil, title: title, creators: author.isEmpty ? [] : [author], language: nil, publisher: nil, opfPath: "",
                        manifest: [], spine: [SpineItem(idref: "pages", path: "", mediaType: "application/pdf", linear: true)], toc: toc,
                        coverPath: nil, pageProgression: rightToLeft ? .rtl : .ltr, hasVerticalWriting: false, isFixedLayout: true, spineSizes: [1])
    }

    public static func fragment(page: Int) -> String { "p\(page)" }
    public static func page(fragment: String?) -> Int? { fragment.flatMap { $0.hasPrefix("p") ? Int($0.dropFirst()) : nil } }

    /// 搜尋每一頁的文字。找到的位置是頁碼。
    public static func search(_ query: String, pageCount: Int, limit: Int = 1000, isCancelled: () -> Bool = { false },
                              text: (Int) -> String) -> SearchResult {
        let q = ChapterText.foldedQuery(query)
        var result = SearchResult(query: query)
        guard !q.isEmpty else { return result }
        for i in 0 ..< pageCount {
            if isCancelled() { break }
            let s = text(i)
            if s.isEmpty { continue }
            let c = ChapterText(plain: s)
            for m in c.matches(q, limit: limit - result.hits.count + 1) {
                if result.hits.count >= limit { result.truncated = true; return result }
                let around = c.context(m, before: 14, after: 46)
                result.hits.append(SearchHit(id: result.hits.count, spine: 0, start: i, end: i + 1, before: around.before, match: around.match, after: around.after))
            }
        }
        return result
    }
}

/// 每一本 PDF 自己的翻法
public struct PageBookOptions: Codable, Equatable, Sendable {
    /// 由右往左翻（直排書）
    public var rightToLeft: Bool
    /// 雙頁時第一頁自己一頁（封面）
    public var firstPageAlone: Bool

    public init(rightToLeft: Bool = false, firstPageAlone: Bool = true) {
        self.rightToLeft = rightToLeft
        self.firstPageAlone = firstPageAlone
    }
}
