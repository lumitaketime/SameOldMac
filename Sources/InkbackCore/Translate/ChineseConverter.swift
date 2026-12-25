import Foundation

/// 簡體和繁體互換，在這台 Mac 上做，不用 AI。
/// 先用系統內建的字表一個字換一個字，再用 ChineseWords 決定一個簡體字對到好幾個繁體字的地方。
/// 換完字數不變，所以可以整段換，再把每個字放回原來的位置（夾在標籤中間也沒關係）。
public struct ChineseConverter: Sendable {
    public enum Direction: String, Codable, Sendable { case toTraditional, toSimplified }

    public var direction: Direction
    /// 橫排的 “ ” ‘ ’ 換成「 」『 』；換成簡體時反過來
    public var quotes: Bool
    /// 軟件 → 軟體
    public var taiwanWords: Bool

    public init(_ direction: Direction = .toTraditional, quotes: Bool = true, taiwanWords: Bool = false) {
        (self.direction, self.quotes, self.taiwanWords) = (direction, quotes, taiwanWords)
    }

    // MARK: - 換字

    /// 換一段文字，字數不變
    public func characters(_ text: [Character]) -> [Character] {
        guard text.contains(where: Self.isHan) || quotes else { return text }
        var out = direction == .toTraditional ? Self.traditional(text) : Self.simplified(text)
        if quotes { Self.changeQuotes(&out, toTraditional: direction == .toTraditional) }
        return out
    }

    public func text(_ s: String) -> String { phrases(String(characters(Array(s)))) }

    /// 人名：第一個字是姓，不看前後文（范、余、于 不會變成 範、餘、於）
    public func name(_ s: String) -> String {
        guard direction == .toTraditional, let first = s.first, let family = Self.families[first], (2 ... 4).contains(s.count) else { return text(s) }
        return String(family) + text(String(s.dropFirst()))
    }

    private static let families: [Character: Character] = [
        "范": "范", "余": "余", "于": "于", "钟": "鍾", "郁": "郁", "曲": "曲", "游": "游", "涂": "涂", "谷": "谷", "种": "种", "沈": "沈", "岳": "岳", "姜": "姜",
        "党": "党", "松": "松", "台": "台", "咸": "咸", "周": "周", "胡": "胡", "向": "向", "征": "征", "卜": "卜", "丑": "丑", "后": "后", "干": "干", "仇": "仇",
    ]

    /// 臺灣用語；會改變字數，所以最後才做
    public func phrases(_ s: String) -> String {
        guard taiwanWords, direction == .toTraditional else { return s }
        var out = "", rest = Substring(s)
        while let c = rest.first {
            if let list = Self.taiwan[c], let hit = list.first(where: { rest.hasPrefix($0.from) }) {
                out += hit.to
                rest = rest.dropFirst(hit.from.count)
            } else {
                out.append(c)
                rest = rest.dropFirst()
            }
        }
        return out
    }

    /// 有沒有要看前後文才知道用哪個繁體字的字：這種段落才需要請 AI 檢查
    static func isAmbiguous(_ s: String) -> Bool { s.contains { ambiguous.contains($0) } }

    private static let ambiguous: Set<Character> = Set(rules.values.filter { r in r.words.contains { $0.target != r.usual } }.map(\.original))

    /// a 和 b 是同一段簡體字的不同繁體寫法
    static func sameSimplified(_ a: String, _ b: String) -> Bool {
        a.count == b.count && icu(Array(a), "Hant-Hans") == icu(Array(b), "Hant-Hans")
    }

    // MARK: - 判斷是簡體還是繁體

    public enum Script: Sendable { case simplified, traditional, notChinese }

    /// 只有簡體（或只有繁體）才會用的字，哪一種比較多
    public static func script(of text: String) -> Script {
        let chars = Array(text.prefix(20000))
        let han = chars.filter(isHan).count
        guard han >= 8, han * 5 >= chars.filter({ !$0.isWhitespace }).count else { return .notChinese }
        let (simple, full) = counts(chars)
        if simple == 0, full == 0 { return .notChinese }
        return simple > full ? .simplified : .traditional
    }

    private static func counts(_ text: [Character]) -> (simple: Int, full: Int) {
        let t = icu(text, "Hans-Hant"), s = icu(text, "Hant-Hans")
        var simple = 0, full = 0
        for i in text.indices where rules[text[i]] == nil || rules[text[i]]!.alwaysChanges {
            if s[i] != text[i] { full += 1 } else if t[i] != text[i] { simple += 1 }
        }
        return (simple, full)
    }

    // MARK: - 內部

    static func isHan(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3400 ... 0x9FFF).contains(v) || (0x20000 ... 0x3FFFF).contains(v) || (0xF900 ... 0xFAFF).contains(v)
    }

    /// 系統內建的對照表。保證字數不變。
    private static func icu(_ text: [Character], _ name: String) -> [Character] {
        let id = StringTransform(name)
        let s = String(text)
        guard let t = s.applyingTransform(id, reverse: false) else { return text }
        let out = Array(t)
        if out.count == text.count { return out }
        return text.map { c in
            guard isHan(c), let one = String(c).applyingTransform(id, reverse: false), one.count == 1 else { return c }
            return one.first ?? c
        }
    }

    private static func traditional(_ text: [Character]) -> [Character] {
        // 混著繁體的書：這一段本來就是繁體，不要動
        let (simple, full) = counts(text)
        if full > simple { return text }
        var out = icu(text, "Hans-Hant")
        for i in text.indices {
            let c = text[i]
            if let rule = rules[c] {
                out[i] = rule.choose(text, i)
            } else if let g = glyphs[out[i]] {
                out[i] = g
            }
        }
        return out
    }

    private static func simplified(_ text: [Character]) -> [Character] {
        var out = icu(text, "Hant-Hans")
        for i in text.indices {
            if let rule = backRules[text[i]] { out[i] = rule.choose(text, i) }
        }
        return out
    }

    private static func changeQuotes(_ s: inout [Character], toTraditional: Bool) {
        let map: [Character: Character] = toTraditional ? ["“": "「", "”": "」", "‘": "『", "’": "』"] : ["「": "“", "」": "”", "『": "‘", "』": "’"]
        for i in s.indices {
            guard let q = map[s[i]] else { continue }
            // 英文的撇號（don’t）不要換
            if s[i] == "’" || s[i] == "‘" {
                let before = i > 0 ? s[i - 1] : " ", after = i + 1 < s.count ? s[i + 1] : " "
                if before.isASCII && before.isLetter || after.isASCII && after.isLetter { continue }
            }
            s[i] = q
        }
    }

    /// 一個多義字的規則
    struct Rule: Sendable {
        struct Word: Sendable {
            var text: [Character]
            /// 這個字在詞裡的第幾個
            var at: Int
            var target: Character
        }
        var original: Character
        var usual: Character
        var words: [Word]
        var alwaysChanges: Bool { usual != original && words.allSatisfy { $0.target != original } }

        /// 蓋到這個位置的詞裡面，長的優先；一樣長的，從比較前面開始的優先
        func choose(_ s: [Character], _ i: Int) -> Character {
            for w in words {
                let start = i - w.at
                guard start >= 0, start + w.text.count <= s.count else { continue }
                var same = true
                for k in w.text.indices where s[start + k] != w.text[k] { same = false; break }
                if same { return w.target }
            }
            return ChineseConverter.byCounting(original, s, i) ?? usual
        }

        init(line: Substring) {
            let groups = line.split(separator: "|").map { $0.split(separator: " ") }
            original = groups[0][0].first!
            usual = groups[0].count > 1 ? groups[0][1].first! : original
            words = []
            for g in groups.dropFirst() {
                let target = g[0].first!
                for w in g.dropFirst() {
                    let chars = Array(w)
                    for (k, c) in chars.enumerated() where c == original { words.append(Word(text: chars, at: k, target: target)) }
                }
            }
            words.sort { ($0.text.count, $0.at) > ($1.text.count, $1.at) }
        }
    }

    private static let numbers = Set("一二三四五六七八九十百千万两几数半〇零0123456789０１２３４５６７８９")

    /// 跟著數量詞的字：「三只」「五里」「两斗」
    private static func byCounting(_ c: Character, _ s: [Character], _ i: Int) -> Character? {
        guard i > 0 else { return nil }
        let before = s[i - 1], after = i + 1 < s.count ? s[i + 1] : " "
        switch c {
        case "只":
            if numbers.contains(before) {
                // 「一只是」「万一只能」不是數量
                if before == "一" || before == "万", "是有能要会不好得想".contains(after) { return nil }
                return "隻"
            }
            if "这那每多整".contains(before) { return "是有能要会不好得在可想为因会像限够需".contains(after) || !isHan(after) ? (isHan(after) ? nil : "隻") : "隻" }
            return nil
        case "里": return numbers.contains(before) ? "里" : nil
        case "斗": return numbers.contains(before) ? "斗" : nil
        case "台": return nil
        default: return nil
        }
    }

    private static func parse(_ table: String) -> [Character: Rule] {
        var out: [Character: Rule] = [:]
        for line in table.split(separator: "\n") where !line.allSatisfy(\.isWhitespace) {
            let r = Rule(line: line)
            out[r.original] = r
        }
        return out
    }

    static let rules = parse(ChineseWords.table)
    static let backRules = parse(ChineseWords.back)

    static let glyphs: [Character: Character] = {
        let a = Array(ChineseWords.glyphs)
        return Dictionary(stride(from: 0, to: a.count - 1, by: 2).map { (a[$0], a[$0 + 1]) }, uniquingKeysWith: { a, _ in a })
    }()

    private static let taiwan: [Character: [(from: String, to: String)]] = {
        let all = ChineseWords.taiwan.split(whereSeparator: { $0 == ";" || $0 == "\n" }).compactMap { p -> (from: String, to: String)? in
            let w = p.split(separator: " ")
            return w.count == 2 ? (String(w[0]), String(w[1])) : nil
        }.sorted { $0.from.count > $1.from.count }
        return Dictionary(grouping: all) { $0.from.first! }
    }()
}
