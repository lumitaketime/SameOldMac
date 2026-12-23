import Foundation

/// 文字整理：只做不改變內容的正規化（全形標點、多餘空白、康熙部首），絕不轉簡繁、不改字
public enum TextCleaner {
    public static func isCJK(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x3400 ... 0x9FFF).contains(u) || (0xF900 ... 0xFAFF).contains(u) || (0x20000 ... 0x3FFFF).contains(u)
            || (0x3040 ... 0x30FF).contains(u) || (0x3100 ... 0x312F).contains(u) || (0x2E80 ... 0x2FDF).contains(u)
            || u == 0x3005 || u == 0x3007
    }

    static func isCJKPunctuation(_ c: Character) -> Bool {
        "，。、；：？！「」『』（）《》〈〉【】〔〕—…～．·　".contains(c)
    }

    static func isWide(_ c: Character) -> Bool { isCJK(c) || isCJKPunctuation(c) }

    /// 一行文字的整理
    public static func clean(_ s: String) -> String {
        var chars = Array(radicals(s).replacingOccurrences(of: "\u{00A0}", with: " "))
        // 中文字之間的空白是辨識時多出來的
        var out: [Character] = []
        for (i, c) in chars.enumerated() {
            if c == " " || c == "\t" {
                guard let prev = out.last, let next = chars[(i + 1)...].first(where: { $0 != " " && $0 != "\t" }) else { continue }
                if isWide(prev) || isWide(next) || prev == " " { continue }
                out.append(" ")
            } else {
                out.append(c)
            }
        }
        chars = out
        // 夾在中文裡的半形標點換成全形
        let map: [Character: Character] = [",": "，", ";": "；", ":": "：", "?": "？", "!": "！", "(": "（", ")": "）",
                                           "｡": "。", "､": "、", "｢": "「", "｣": "」", "﹁": "「", "﹂": "」", "﹃": "『", "﹄": "』",
                                           "︵": "（", "︶": "）", "︿": "〈", "﹀": "〉", "︽": "《", "︾": "》", "︰": "：", "﹐": "，", "﹑": "、"]
        for i in chars.indices {
            let c = chars[i]
            guard let full = map[c] else {
                // 句尾的半形句點
                if c == ".", i > 0, isCJK(chars[i - 1]), i + 1 >= chars.count || isWide(chars[i + 1]) { chars[i] = "。" }
                continue
            }
            if c.isASCII {
                let prev = i > 0 ? chars[i - 1] : nil, next = i + 1 < chars.count ? chars[i + 1] : nil
                let nearWide = (prev.map(isWide) ?? false) || (next.map(isWide) ?? false)
                if !nearWide { continue }
            }
            chars[i] = full
        }
        var t = String(chars)
        // 連續的點是刪節號，連續的橫線是破折號
        t = replace(t, #"[.．·・⋯…]{3,}|…+|⋯+"#, with: "……")
        t = replace(t, #"(?<=[\p{Han}，。」』）])[-—–ー─━]{2,}(?=[\p{Han}「『（])"#, with: "——")
        // 書裡不會有底線：是「一」認錯了
        t = replace(t, #"(?<=\p{Han})_|_(?=\p{Han})"#, with: "一")
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func replace(_ s: String, _ pattern: String, with r: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: r)
    }

    /// 康熙部首與部首補充區的字元換成一般漢字
    public static func radicals(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { (0x2E80 ... 0x2FDF).contains($0.value) }) else { return s }
        let supplement: [UInt32: String] = [0x2E9F: "母", 0x2EF3: "龟", 0x2ED1: "長", 0x2ED8: "青", 0x2EC4: "西", 0x2EE9: "黄",
                                            0x2EA0: "民", 0x2E81: "厂", 0x2E84: "乙", 0x2E88: "刀", 0x2E8C: "小", 0x2E92: "巳",
                                            0x2EAB: "目", 0x2EB6: "羊", 0x2ED6: "阜", 0x2EE2: "馬", 0x2EE4: "鬼"]
        var out = ""
        for u in s.unicodeScalars {
            if (0x2F00 ... 0x2FDF).contains(u.value) {
                out += String(u).precomposedStringWithCompatibilityMapping
            } else if let r = supplement[u.value] {
                out += r
            } else {
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// 接起上下兩行：中文直接接，西文補空白，行尾連字號拿掉
    public static func join(_ a: String, _ b: String) -> String {
        guard let l = a.last, let f = b.first else { return a + b }
        if isWide(l) || isWide(f) { return a + b }
        if l == "-", f.isLowercase { return String(a.dropLast()) + b }
        return a + " " + b
    }

    /// 頁碼：阿拉伯數字、國字、羅馬數字，前後可以有橫線或點
    public static func isPageNumber(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: " -—–·•．.～~()（）[]【】〔〕|｜／/　*＊"))
        guard !t.isEmpty, t.count <= 6 else { return false }
        if t.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        if t.allSatisfy({ "〇○零一二三四五六七八九十百廿卅".contains($0) }) { return true }
        if t.allSatisfy({ "ivxlcIVXLC".contains($0) }) { return true }
        if t.hasPrefix("第"), t.hasSuffix("頁") { return true }
        return false
    }
}
