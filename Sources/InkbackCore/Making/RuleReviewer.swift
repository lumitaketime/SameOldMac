import Foundation

/// M4 的規則部分：上下文幾乎不可能有別的寫法的形近字，直接產生修改。
/// 每一處都記成修改清單（source: rule），可以查、也可以還原。
public enum RuleReviewer {
    /// 「日」前面接這些字時，就真的是「日」
    private static let dayPrefixes: Set<Character> = Set("0123456789０１２３４５６７８９〇○零一二三四五六七八九十廿卅百元今昨明翌次每某當即生忌假節週周星期本同前後他終整半數多幾近往昔白吉末落旭紅烈平")

    private static let eyePrefixes: Set<Character> = Set("題節項書名數條篇綱科品頭眉耳雙注側醒奪張閉盲心")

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
                for i in c.indices where c[i] == "日" || c[i] == "目" || c[i] == "曰" {
                    // 「子日：「學而…」→ 曰
                    var j = i + 1
                    while j < c.count, c[j] == " " { j += 1 }
                    let colon = j < c.count && (c[j] == "：" || c[j] == ":" || c[j] == "︰")
                    if colon {
                        j += 1
                        while j < c.count, c[j] == " " { j += 1 }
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

    /// 重新產生規則修改，保留人工與大模型的；使用者退回過的規則修改不再套用
    static func merge(_ old: [Patch], with rules: [Patch]) -> [Patch] {
        let kept = old.filter { $0.source != .rule || $0.status == .rejected }
        let rejected = Set(kept.filter { $0.source == .rule }.map(\.id))
        return kept + rules.filter { !rejected.contains($0.id) }
    }
}
