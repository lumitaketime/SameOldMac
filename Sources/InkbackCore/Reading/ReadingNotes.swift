import Foundation

/// 螢光筆的顏色；underline 是只畫底線
public enum MarkColor: String, Codable, CaseIterable, Sendable, Identifiable {
    case yellow, green, blue, pink, purple, underline
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .yellow: return "黃色"
        case .green: return "綠色"
        case .blue: return "藍色"
        case .pink: return "粉紅色"
        case .purple: return "紫色"
        case .underline: return "底線"
        }
    }
}

public struct ReadingBookmark: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var spine: Int
    public var offset: Int
    /// 那一頁開頭的幾個字
    public var excerpt: String
    public var chapter: String
    public var created: Date

    public init(spine: Int, offset: Int, excerpt: String, chapter: String, created: Date = Date()) {
        id = UUID().uuidString
        self.spine = spine; self.offset = offset; self.excerpt = excerpt; self.chapter = chapter
        self.created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
    }
}

/// 螢光筆；note 不是空的就是有筆記
public struct ReadingHighlight: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var spine: Int
    public var start: Int
    public var end: Int
    public var text: String
    public var color: MarkColor
    public var note: String
    public var chapter: String
    public var created: Date
    public var modified: Date

    public init(spine: Int, start: Int, end: Int, text: String, color: MarkColor, note: String = "", chapter: String, created: Date = Date()) {
        id = UUID().uuidString
        self.spine = spine; self.start = start; self.end = end; self.text = text; self.color = color
        self.note = note; self.chapter = chapter
        self.created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
        modified = self.created
    }

    public func overlaps(_ s: Int, _ e: Int) -> Bool { start < e && s < end }
}

/// 一本書的書籤、螢光筆、筆記（<書庫>/Notes/<書ID>.json）
public struct ReadingNotes: Codable, Equatable, Sendable {
    public var version = 1
    public private(set) var bookmarks: [ReadingBookmark] = []
    public private(set) var highlights: [ReadingHighlight] = []

    public init() {}

    public var isEmpty: Bool { bookmarks.isEmpty && highlights.isEmpty }

    // MARK: 書籤

    public mutating func add(_ b: ReadingBookmark) {
        bookmarks.append(b)
        bookmarks.sort { ($0.spine, $0.offset) < ($1.spine, $1.offset) }
    }

    /// 這個畫面裡的書籤
    public func bookmarks(spine: Int, _ range: Range<Int>) -> [ReadingBookmark] {
        bookmarks.filter { $0.spine == spine && range.contains($0.offset) }
    }

    public mutating func removeBookmarks(_ ids: Set<String>) { bookmarks.removeAll { ids.contains($0.id) } }

    // MARK: 螢光筆

    public func highlight(_ id: String) -> ReadingHighlight? { highlights.first { $0.id == id } }

    /// 畫一段。和舊的重疊就合併成一段，用新的顏色，筆記接在一起。回傳合併後的那一段。
    /// text：取得某一段的文字
    @discardableResult
    public mutating func highlight(spine: Int, start: Int, end: Int, color: MarkColor, chapter: String, text: (Int, Int) -> String) -> ReadingHighlight? {
        guard start < end else { return nil }
        var s = start, e = end
        var old: [ReadingHighlight] = []
        // 合併之後變長，可能又碰到別段
        while true {
            let more = highlights.filter { h in h.spine == spine && h.overlaps(s, e) && !old.contains { $0.id == h.id } }
            if more.isEmpty { break }
            old += more
            s = min(s, more.map(\.start).min() ?? s)
            e = max(e, more.map(\.end).max() ?? e)
        }
        old.sort { $0.start < $1.start }
        let note = old.map(\.note).filter { !$0.isEmpty }.joined(separator: "\n")
        var h = ReadingHighlight(spine: spine, start: s, end: e, text: text(s, e), color: color, note: note, chapter: chapter)
        if let first = old.first {
            h.id = first.id
            h.created = first.created
        }
        let gone = Set(old.map(\.id))
        highlights.removeAll { gone.contains($0.id) }
        highlights.append(h)
        sortHighlights()
        return h
    }

    public mutating func setColor(_ c: MarkColor, _ id: String) { change(id) { $0.color = c } }
    public mutating func setNote(_ n: String, _ id: String) { change(id) { $0.note = n.trimmingCharacters(in: .whitespacesAndNewlines) } }
    public mutating func removeHighlight(_ id: String) { highlights.removeAll { $0.id == id } }

    private mutating func change(_ id: String, _ body: (inout ReadingHighlight) -> Void) {
        guard let i = highlights.firstIndex(where: { $0.id == id }) else { return }
        let before = highlights[i]
        body(&highlights[i])
        if highlights[i] != before { highlights[i].modified = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }
    }

    private mutating func sortHighlights() { highlights.sort { ($0.spine, $0.start) < ($1.spine, $1.start) } }

    // MARK: 書的內容改過之後

    /// 把每一處換算到新的內容；整段都不見了的留在最接近的地方，不會丟掉
    public func moved(by mover: BookMover) -> ReadingNotes {
        var out = self
        for i in out.bookmarks.indices {
            (out.bookmarks[i].spine, out.bookmarks[i].offset) = mover.move(spine: bookmarks[i].spine, offset: bookmarks[i].offset)
        }
        for i in out.highlights.indices {
            let h = highlights[i]
            let a = mover.move(spine: h.spine, offset: h.start), b = mover.move(spine: h.spine, offset: h.end, isEnd: true)
            out.highlights[i].spine = a.spine
            out.highlights[i].start = a.offset
            out.highlights[i].end = max(a.offset + 1, b.offset)
            if let t = mover.new.chapter(a.spine)?.text(a.offset, max(a.offset + 1, b.offset)), !t.isEmpty { out.highlights[i].text = t }
        }
        out.bookmarks.sort { ($0.spine, $0.offset) < ($1.spine, $1.offset) }
        out.sortHighlights()
        return out
    }

    // MARK: 讀寫

    public static func load(_ url: URL) throws -> ReadingNotes {
        guard FileManager.default.fileExists(atPath: url.path) else { return ReadingNotes() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(ReadingNotes.self, from: Data(contentsOf: url))
    }

    public func save(_ url: URL) throws {
        if isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(self).write(to: url, options: .atomic)
    }
}

/// 同一章改過幾個字之後，舊的位置在新的文字裡是哪裡
public struct TextMover: Sendable {
    let old: [UInt16]
    let new: [UInt16]
    /// 前面有幾個字一樣、後面有幾個字一樣
    let prefix: Int
    let suffix: Int

    public init(from old: [UInt16], to new: [UInt16]) {
        self.old = old
        self.new = new
        let n = min(old.count, new.count)
        var p = 0
        while p < n, old[p] == new[p] { p += 1 }
        var s = 0
        while s < n - p, old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        prefix = p
        suffix = s
    }

    /// 兩份文字有多像（0～1）
    public var likeness: Double {
        let n = max(old.count, new.count)
        return n == 0 ? 1 : Double(prefix + suffix) / Double(n)
    }

    /// 第 offset 個字現在在哪裡。isEnd：offset 是一段文字的結尾（跟著前一個字走，不是後一個字）
    public func move(_ offset: Int, isEnd: Bool = false) -> Int {
        let o = min(max(offset, 0), old.count)
        if o < prefix || isEnd && o == prefix { return o }
        if o > old.count - suffix || !isEnd && o == old.count - suffix { return new.count - (old.count - o) }
        // 夾在兩處修改中間：找後面（或前面）同樣的幾個字。答案一定在有改動的那一段裡。
        let middle = old.count - suffix - prefix, newMiddle = new.count - suffix - prefix
        let guess = prefix + Int((Double(o - prefix) / Double(max(middle, 1)) * Double(max(newMiddle, 0))).rounded())
        for backward in [isEnd, !isEnd] {
            for length in [16, 8, 4] {
                if backward {
                    if o >= length, let at = nearest(Array(old[o - length ..< o]), to: guess - length, within: prefix - length ... new.count - suffix - length) { return at + length }
                } else if o + length <= old.count, let at = nearest(Array(old[o ..< o + length]), to: guess, within: prefix ... new.count - suffix) {
                    return at
                }
            }
        }
        return min(max(guess, 0), new.count)
    }

    /// 新文字裡離 at 最近的同一段字
    private func nearest(_ needle: [UInt16], to at: Int, within range: ClosedRange<Int>) -> Int? {
        let from = max(0, range.lowerBound), to = min(new.count - needle.count, range.upperBound)
        guard from <= to else { return nil }
        var best: Int?
        for i in from ... to where new[i] == needle[0] {
            if let b = best, abs(b - at) <= abs(i - at) { continue }
            if new[i ..< i + needle.count].elementsEqual(needle) { best = i }
        }
        return best
    }
}

/// 整本書改過之後的位置換算
public final class BookMover: @unchecked Sendable {
    let old: BookTexts
    let new: BookTexts
    private var movers: [Int: (spine: Int, mover: TextMover)] = [:]

    public init(from old: BookTexts, to new: BookTexts) {
        self.old = old
        self.new = new
    }

    public func move(spine: Int, offset: Int, isEnd: Bool = false) -> (spine: Int, offset: Int) {
        guard let m = mover(spine) else { return (min(max(spine, 0), max(0, new.paths.count - 1)), 0) }
        return (m.spine, m.mover.move(offset, isEnd: isEnd))
    }

    private func mover(_ spine: Int) -> (spine: Int, mover: TextMover)? {
        if let m = movers[spine] { return m }
        guard let a = old.chapter(spine) else { return nil }
        // 章數沒變就是同一章；切章變了的話，看前後兩章哪一章最像
        var best: (spine: Int, mover: TextMover)?
        for i in [spine, spine - 1, spine + 1, spine - 2, spine + 2] {
            guard let b = new.chapter(i) else { continue }
            let m = TextMover(from: a.raw, to: b.raw)
            if best == nil || m.likeness > best!.mover.likeness { best = (i, m) }
            if m.likeness > 0.5 { break }
        }
        movers[spine] = best
        return best
    }
}
