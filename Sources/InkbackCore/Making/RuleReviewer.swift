import Foundation

/// M4 的規則部分：上下文幾乎不可能有別的寫法的形近字，直接產生修改。
/// 每一處都記成修改清單（source: rule），可以查、也可以還原。
public enum RuleReviewer {
    /// 「日」前面接這些字時，就真的是「日」
    private static let dayPrefixes: Set<Character> = Set("0123456789０１２３４５６７８９〇○零一二三四五六七八九十廿卅百元今昨明翌次每某當即生忌假節週周星期本同前後他終整半數多幾近往昔白吉末落旭紅烈平")

    private static let eyePrefixes: Set<Character> = Set("題節項書名數條篇綱科品頭眉耳雙注側醒奪張閉盲心")

    /// 認錯之後不成詞的寫法。只收絕對不會是原文的：前後接上某些字就可能成立的，用 notAfter、notBefore 排除。
    private struct Word {
        let wrong: String, right: String
        var notAfter: Set<Character> = []
        var notBefore: Set<Character> = []
    }

    private static let words: [Word] = [
        Word(wrong: "己經", right: "已經", notAfter: ["克", "自"]),
        Word(wrong: "早己", right: "早已"),
        Word(wrong: "業己", right: "業已"),
        Word(wrong: "自已的", right: "自己的"),
        Word(wrong: "間題", right: "問題", notAfter: Set("中期時之其空夜世人民房這那每一兩幾")),
        Word(wrong: "疑間", right: "疑問"),
        Word(wrong: "詢間", right: "詢問"),
        Word(wrong: "質間", right: "質問"),
        Word(wrong: "訪間", right: "訪問"),
        Word(wrong: "顧間", right: "顧問"),
        Word(wrong: "慰間", right: "慰問"),
        Word(wrong: "審間", right: "審問"),
        Word(wrong: "間曰", right: "問曰"),
        Word(wrong: "間日：", right: "問日："),
    ]

    private static func wordPatches(_ line: ScanLine, _ c: [Character]) -> [Patch] {
        var out: [Patch] = []
        for w in words {
            let wrong = Array(w.wrong), right = Array(w.right)
            guard c.count >= wrong.count else { continue }
            for s in 0 ... c.count - wrong.count where Array(c[s ..< s + wrong.count]) == wrong {
                if s > 0, w.notAfter.contains(c[s - 1]) { continue }
                let end = s + wrong.count
                if end < c.count, w.notBefore.contains(c[end]) { continue }
                for k in wrong.indices where wrong[k] != right[k] {
                    let i = s + k
                    out.append(Patch(id: String(format: "p%03d-b%d-l%d-r%d", line.page, line.block, line.line, i), page: line.page,
                                     block: line.block, line: line.line, charStart: i, charEnd: i + 1, before: String(wrong[k]),
                                     after: String(right[k]), source: .rule, model: nil,
                                     reason: "「\(w.wrong)」不成詞，應為「\(w.right)」", status: .auto))
                }
            }
        }
        return out
    }

    private static func count(_ pattern: String, _ s: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return re.numberOfMatches(in: s, range: NSRange(s.startIndex..., in: s))
    }

    public static func patches(for pages: [ScanPage]) -> [Patch] {
        var out: [Patch] = []
        // 這本書「曰」後面習慣有冒號嗎？Vision 常漏掉緊貼著引號的冒號
        let all = pages.flatMap { $0.lines.map(\.text) }.joined(separator: "\n")
        let with = count(#"[日曰]\s?[：:]\s?[「『]"#, all), without = count(#"[日曰]\s?[「『]"#, all)
        let usesColon = with >= 5 && Double(with) > 0.2 * Double(with + without)
        for page in pages {
            for line in page.lines {
                let c = Array(line.text)
                out += wordPatches(line, c)
                for i in c.indices where c[i] == "日" || c[i] == "目" || c[i] == "曰" {
                    // 「子日：「學而…」→ 曰
                    var j = i + 1
                    while j < c.count, c[j].isWhitespace { j += 1 }
                    let colon = j < c.count && (c[j] == "：" || c[j] == ":" || c[j] == "︰")
                    if colon {
                        j += 1
                        while j < c.count, c[j].isWhitespace { j += 1 }
                    }
                    let quote = j < c.count && "「『｢“\"﹁﹃".contains(c[j])
                    // 冒號在行尾，引號在下一行，也算
                    guard quote || (colon && j >= c.count) else { continue }
                    if i > 0, c[i] == "日" && dayPrefixes.contains(c[i - 1]) || c[i] == "目" && eyePrefixes.contains(c[i - 1]) { continue }
                    let after = "曰" + (usesColon && !colon ? "：" : "")
                    guard after != String(c[i]) else { continue }
                    out.append(Patch(id: String(format: "p%03d-b%d-l%d-r%d", line.page, line.block, line.line, i), page: line.page,
                                     block: line.block, line: line.line, charStart: i, charEnd: i + 1, before: String(c[i]), after: after,
                                     source: .rule, model: nil, reason: "後面接引語，應為「曰」", status: .auto))
                }
            }
        }
        return out
    }

    /// 換上重新產生的自動修改（規則與大模型）。人工改的、使用者採用或退回過的都保留，不再重複提出。
    static func merge(_ old: [Patch], with fresh: [Patch]) -> [Patch] {
        let kept = old.filter { $0.source == .human || $0.status == .rejected || $0.status == .human }
        let decided = Set(kept.map(\.key))
        return kept + fresh.filter { !decided.contains($0.key) }
    }
}
