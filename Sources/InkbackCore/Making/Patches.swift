import Foundation

/// 對辨識結果的一處修改（SPEC 第 8 節）。原始辨識結果永遠不改，輸出時才套用。
public struct Patch: Codable, Equatable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable { case candidate, model, vlm, human, rule }
    public enum Status: String, Codable, Sendable { case auto, pending, rejected, human }

    public var id: String
    public var page: Int
    public var block: Int
    public var line: Int
    /// 在這一行原始文字裡的位置（以字計算，不含 charEnd）
    public var charStart: Int
    public var charEnd: Int
    public var before: String
    public var after: String
    public var source: Source
    public var model: String?
    public var reason: String?
    public var status: Status

    enum CodingKeys: String, CodingKey {
        case id, page, block, line, before, after, source, model, reason, status
        case charStart = "char_start", charEnd = "char_end"
    }

    public var applies: Bool { status == .auto || status == .human }

    /// 使用者把一行改成 text：只記下真正不同的那一段。沒有不同就回傳 nil。
    public static func human(_ l: ScanLine, text: String) -> Patch? {
        let old = Array(l.text), new = Array(text)
        guard old != new else { return nil }
        var a = 0
        while a < old.count, a < new.count, old[a] == new[a] { a += 1 }
        var b = 0
        while b < old.count - a, b < new.count - a, old[old.count - 1 - b] == new[new.count - 1 - b] { b += 1 }
        return Patch(id: String(format: "p%03d-b%d-l%d-human", l.page, l.block, l.line), page: l.page, block: l.block, line: l.line,
                     charStart: a, charEnd: old.count - b, before: String(old[a ..< old.count - b]), after: String(new[a ..< new.count - b]),
                     source: .human, model: nil, reason: nil, status: .human)
    }

    /// 套用到一行文字。位置和原文對不上的修改會被略過。
    public static func apply(_ patches: [Patch], to text: String) -> String {
        let original = Array(text)
        var chars = original
        var limit = original.count + 1
        // 從後面往前套，前面的位置才不會跑掉；重疊的只套一個，人工的優先
        for p in patches.filter(\.applies).sorted(by: { ($0.charEnd, $0.source == .human ? 1 : 0) > ($1.charEnd, $1.source == .human ? 1 : 0) }) {
            guard p.charStart >= 0, p.charStart <= p.charEnd, p.charEnd <= original.count, p.charEnd < limit || limit > original.count,
                  String(original[p.charStart ..< p.charEnd]) == p.before else { continue }
            chars.replaceSubrange(p.charStart ..< p.charEnd, with: Array(p.after))
            limit = p.charStart + 1
        }
        return String(chars)
    }
}

extension MakeProject {
    public var patches: URL { root.appendingPathComponent("review/patches.jsonl") }

    public func loadPatches() -> [Patch] {
        guard let text = try? String(contentsOf: patches, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Patch.self, from: Data($0.utf8)) }
    }

    public func savePatches(_ list: [Patch]) throws {
        try FileManager.default.createDirectory(at: patches.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = try list.map { String(decoding: try e.encode($0), as: UTF8.self) }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: patches, options: .atomic)
    }

    /// 使用者改好的一行；改回原樣就移除修改
    public func setHumanText(_ text: String, for line: ScanLine) throws {
        var all = loadPatches().filter { !($0.source == .human && $0.page == line.page && $0.block == line.block && $0.line == line.line) }
        if let p = Patch.human(line, text: text) {
            all.append(p)
        } else {
            // 改回和辨識結果一樣：這一行的自動修改都退回
            for i in all.indices where all[i].page == line.page && all[i].block == line.block && all[i].line == line.line {
                all[i].status = .rejected
            }
        }
        try savePatches(all)
    }

    /// 套用修改後的一頁
    public static func apply(_ patches: [Patch], to page: ScanPage) -> ScanPage {
        let mine = Dictionary(grouping: patches.filter { $0.page == page.page }) { "\($0.block)-\($0.line)" }
        guard !mine.isEmpty else { return page }
        var out = page
        for i in out.lines.indices {
            guard let list = mine["\(out.lines[i].block)-\(out.lines[i].line)"], !out.lines[i].candidates.isEmpty else { continue }
            // 人工改過的一行以人工為準
            let human = list.filter { $0.source == .human }
            out.lines[i].candidates[0].text = Patch.apply(human.isEmpty ? list : human, to: out.lines[i].text)
        }
        return out
    }
}
